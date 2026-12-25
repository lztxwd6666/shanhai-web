const extendedPreferences = require("./extended_preferences_fixture.cjs")();
const protectedUpload = require("./protected_upload_fixture.cjs")();
const archiveRedirect = require("./archive_redirect_fixture.cjs");
const conditionalWrite = require("./conditional_write_fixture.cjs")();
const exchangeReport = require("./client_exchange_report.cjs")();
const clientReport = require("./client_report_stream.cjs")();
const requestId = require("./request_id_loopback.cjs")();
const scopedCookie = require("./scoped_cookie_fixture.cjs");
const coldUpload = require("./cold_upload_fixture.cjs")();
const streamEdit = require("./stream_edit_fixture.cjs")();
const gracefulDrain = require("./h2_goaway_fixture.cjs")();
const http2 = require('http2');
const fs = require('fs');
const { NGHTTP2_CANCEL, NGHTTP2_FLAG_END_STREAM } = http2.constants;
const [keyPath, certPath, portPath, initialWindow = '4096', controlPath] = process.argv.slice(2);
const key = fs.readFileSync(keyPath);
const cert = fs.readFileSync(certPath);
let heldStartup;
let startupReady;
let startupSeen = false;
let privateFlowReports = 0;
const startupContext = controlPath ? require('node:tls').createSecureContext({ key, cert }) : undefined;
const server = http2.createSecureServer({
  key, cert,
  settings: { maxConcurrentStreams: Number(process.env.SHANHAI_FIXTURE_MAX_STREAMS || 2), initialWindowSize: Number(initialWindow) },
  ...(controlPath ? { SNICallback(name, done) {
    if (startupSeen || name !== 'localhost') {
      done(null, startupContext);
      return;
    }
    startupSeen = true;
    heldStartup = () => done(null, startupContext);
    if (startupReady) startupReady.end('startup observed');
  } } : {}),
});
if (controlPath) {
  const control = require('node:http').createServer((req, res) => {
    if (req.url === '/startup-ready') {
      if (heldStartup) res.end('startup observed');
      else startupReady = res;
    } else if (req.url === '/startup-release' && heldStartup) {
      const release = heldStartup;
      heldStartup = undefined;
      release();
      res.end('startup released');
    } else {
      res.writeHead(404).end();
    }
  });
  control.listen(0, '127.0.0.1', () => {
    fs.writeFileSync(controlPath, String(control.address().port), 'utf8');
  });
}
const pumpH2Modes = new Map();
let nextSession = 1;
let sessions = 0;
let active = 0;
let maxActive = 0;
let dropOnce = 0;
let dropPost = 0;
let pingAcks = 0;
let goawayOnce = 0;
let calendarSession;
let receiptPosts = 0;
let receiptGets = 0;
let receiptSubmit;
const replacements = new Map();
const editableCatalog = new Map(['/catalog-edit/9', '/catalog-edit/10'].map(path => [path, { title: 'Original', edition: 2 }]));
let draftSource;
let draftDestinationCount = 0;
let savedSession;
let savePosts = 0;
let earlyUpload;
let earlySibling;
function finishEarly() {
  if (!earlyUpload || !earlySibling || earlyUpload.bytes !== 1024 || earlyUpload.sent) return;
  earlyUpload.sent = true;
  earlyUpload.stream.respond({ ':status': 413, 'content-type': 'text/plain' });
  earlyUpload.stream.end('upload too large');
  text(earlySibling, String(earlySibling.session.__id));
}
server.on('session', (session) => {
  session.__id = nextSession++;
  sessions++;
  session.on('close', () => {});
  session.on('error', () => {});
});
function text(stream, body) {
  if (stream.destroyed || stream.closed) return;
  try {
    stream.respond({ ':status': 200, 'content-type': 'text/plain' });
    stream.end(body);
  } catch (_) {}
}
function uploadFirstSeen(stream) {
  stream.respond({ ':status': 200, 'x-fixture-session': String(stream.session.__id) });
  stream.end('first chunk received');
}
server.on('stream', (stream, headers, flags) => {
  const method = headers[':method'];
  const path = headers[':path'] || '/';
  active++;
  if (active > maxActive) maxActive = active;
  let done = false;
  const finish = () => { if (!done) { done = true; active--; } };
  stream.on('close', finish);
  stream.on('error', finish);
  if (gracefulDrain(path, method, stream)) return;
  if (protectedUpload(path, method, headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername,
    connection: stream.session.__id, proxied: false,
  }, (status, body, fields) => {
    finish();
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body), ...fields });
    stream.end(body);
  })) return;
  if (path === '/metadata-alias' || path === '/metadata-book') {
    const isAlias = path === '/metadata-alias';
    finish();
    stream.respond({
      ':status': isAlias ? 303 : 200,
      ...(isAlias ? { location: '/metadata-book' } : {}),
      'content-length': isAlias ? '0' : '5',
      'x-fixture-method': method,
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: isAlias || method === 'HEAD' });
    if (!isAlias && method !== 'HEAD') stream.end('books');
    return;
  }
  if (scopedCookie(path, headers, (text, fields) => {
    stream.respond({ ':status': 200, 'content-length': String(Buffer.byteLength(text)), ...fields });
    stream.end(text);
  })) return;
  if (coldUpload(path, method, headers, stream, String(stream.session.__id), stream.session.alpnProtocol, (status, body, fields = {}) => {
    finish();
    stream.respond({
      ':status': status,
      'content-length': String(Buffer.byteLength(body)),
      ...fields,
      ...(path === '/unknown-upload' ? {
        'x-fixture-initial-window': String(stream.session.localSettings.initialWindowSize),
      } : {}),
    });
    stream.end(body);
  })) return;

  if (requestId(path, method, headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername,
    session: stream.session.__id, streamId: stream.id, proxied: false,
  }, (status, body, fields) => {
    finish();
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body), ...fields });
    stream.end(body);
  })) return;

  if (exchangeReport(path, method, headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername,
  }, (status, body) => {
    finish();
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body) });
    stream.end(body);
  }, (fields, first, second) => {
    stream.respond({ ':status': 200, ...fields }, { waitForTrailers: true });
    stream.on('wantTrailers', () => {
      finish();
      stream.sendTrailers({ 'x-report-complete': 'yes' });
    });
    stream.write(first);
    return () => stream.end(second);
  })) return;

  if (clientReport(path, method, headers, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername, proxied: false,
  }, (status, body) => {
    finish();
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body) });
    stream.end(body);
  }, (fields, first, second) => {
    stream.respond({ ':status': 200, ...fields }, { waitForTrailers: true });
    stream.on('wantTrailers', () => {
      finish();
      stream.sendTrailers({ 'x-report-complete': 'yes' });
    });
    stream.write(first);
    return () => stream.end(second);
  })) return;

  if (streamEdit(path, method, headers, stream, (status, body) => {
    finish();
    stream.respond({
      ':status': status,
      'content-length': String(Buffer.byteLength(body)),
      'x-fixture-protocol': stream.session.alpnProtocol,
    });
    stream.end(body);
  })) return;

  if (controlPath && path === '/startup-receipt') {
    finish();
    stream.respond({
      ':status': 200,
      'x-fixture-session': String(stream.session.__id),
    });
    stream.end('startup receipt');
    return;
  }
  if (extendedPreferences(path, method, headers, stream, (status, body, fields) => {
    finish();
    stream.respond({
      ':status': status, 'content-length': Buffer.byteLength(body),
      'x-fixture-protocol': stream.session.alpnProtocol,
      'x-fixture-connection': String(stream.session.__id),
      'x-fixture-initial-window': String(stream.session.localSettings.initialWindowSize),
      ...fields,
    });
    stream.end(body);
  })) return;
  if (path === '/private-flow-report') {
    const expected = Buffer.from('{"report":"' + 'r'.repeat(8179) + '"}');
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      finish();
      const body = Buffer.concat(parts);
      const count = privateFlowReports += 1;
      const valid = count === 1 && method === 'POST' && stream.session.alpnProtocol === 'h2' &&
        headers['content-length'] === String(expected.length) &&
        headers['content-type'] === 'application/json' && headers.accept === 'text/plain' &&
        headers.cookie === 'theme=light' && body.equals(expected);
      stream.respond({
        ':status': valid ? 201 : 400,
        'x-fixture-report-count': String(count),
        ...(valid ? { 'set-cookie': 'theme=dark' } : {}),
      });
      stream.end(valid ? 'accepted exact 8192-byte report' : 'unexpected report');
    });
    return;
  }
  if (path === '/zero-upload-receipt') {
    let bytes = 0;
    stream.on('data', chunk => bytes += chunk.length);
    stream.on('end', () => {
      finish();
      const valid = method === 'POST' && headers['content-length'] === '0' &&
        headers['transfer-encoding'] === undefined && bytes === 0 &&
        stream.session.alpnProtocol === 'h2';
      const receipt = valid ? 'empty upload accepted' : 'unexpected upload';
      stream.respond({
        ':status': valid ? 202 : 400,
        'content-length': String(Buffer.byteLength(receipt)),
        'x-fixture-protocol': stream.session.alpnProtocol,
      });
      stream.end(receipt);
    });
    return;
  }
  const uploadMatch = /^\/pump-(jar|first-chunk|receipt)\?mode=(h2(?:-unknown)?(?:-nested)?)$/.exec(path);
  if (uploadMatch) {
    const [, route, mode] = uploadMatch;
    if (!pumpH2Modes.has(mode)) pumpH2Modes.set(mode, { count: 0 });
    const upload = pumpH2Modes.get(mode);
    const unknown = mode.includes('-unknown');
    const nested = mode.endsWith('-nested');
    if (route === 'jar') {
      finish();
      const initial = headers.cookie === undefined;
      if (initial) upload.seed = stream.session.__id;
      const dark = headers.cookie === 'theme=dark';
      const body = initial ? 'light preference saved' : dark ? 'dark preference retained' : 'unexpected preference';
      stream.respond({
        ':status': initial || dark ? 200 : 400,
        'content-length': String(Buffer.byteLength(body)),
        'x-fixture-session': String(stream.session.__id),
        'x-fixture-upload-count': String(upload.count),
        ...(initial ? { 'set-cookie': 'theme=light; Path=/' } : {}),
      });
      stream.end(body);
      return;
    }
    if (route === 'first-chunk') {
      finish();
      if (nested) upload.nested = stream.session.__id;
      if (upload.seen) uploadFirstSeen(stream);
      else upload.waiter = stream;
      return;
    }
    if (route === 'receipt') {
      upload.count++;
      let body = '';
      stream.on('data', chunk => {
        body += chunk.toString();
        if (!upload.seen && body === 'first ') {
          upload.seen = true;
          if (upload.waiter) uploadFirstSeen(upload.waiter);
        }
      });
      stream.on('end', () => {
        finish();
        const valid = upload.seen && method === 'POST' &&
          (unknown || stream.session.__id === upload.seed) &&
          (!nested || (upload.nested !== undefined &&
            upload.nested !== upload.seed)) &&
          (unknown
            ? headers['content-length'] === undefined && headers['transfer-encoding'] === undefined
            : headers['content-length'] === '12') &&
          headers['content-type'] === 'application/octet-stream' &&
          headers.cookie === 'theme=light' && headers.accept === 'text/plain' &&
          headers['accept-encoding'] === 'identity' &&
          body === 'first second' && stream.session.alpnProtocol === 'h2';
        const receipt = valid ? 'verified streaming receipt' : 'unexpected upload';
        stream.respond({
          ':status': valid ? 201 : 400,
          'content-length': String(Buffer.byteLength(receipt)),
          'x-fixture-protocol': stream.session.alpnProtocol,
          'x-fixture-session': String(stream.session.__id),
          ...(valid ? { 'set-cookie': 'theme=dark; Path=/' } : {}),
        });
        stream.end(receipt);
      });
      return;
    }
  }
  if (path === '/reset') {
    stream.close(NGHTTP2_CANCEL);
    return;
  }
  if (path === '/wait') {
    return;
  }
  if (path === '/stats') {
    finish();
    text(stream, `sessions=${sessions} max_active=${maxActive} active=${active} drop_once=${dropOnce} drop_post=${dropPost} ping_acks=${pingAcks}`);
    return;
  }
  if (path === '/drop-post') {
    dropPost++;
    stream.session.destroy();
    return;
  }
  if (path === '/drop-once') {
    dropOnce++;
    if (dropOnce === 1) {
      stream.session.destroy();
      return;
    }
    finish();
    text(stream, 'recovered');
    return;
  }
  if (path === '/goaway') {
    const sess = stream.session;
    const lastId = stream.id;
    finish();
    // Send GOAWAY before the response bytes: the client has processed the
    // drain signal by the time its request completes, with no timer race.
    try { sess.goaway(0, lastId); } catch (_) {}
    text(stream, 'bye');
    return;
  }
  if (path === '/ping') {
    stream.session.ping((err) => {
      if (err) { stream.close(NGHTTP2_CANCEL); return; }
      pingAcks++;
      finish();
      text(stream, 'pong');
    });
    return;
  }
  if (path.startsWith('/slow')) {
    const url = new URL(path, 'https://x');
    const id = url.searchParams.get('id') || 'x';
    const ms = Number(url.searchParams.get('ms') || '100');
    let body = '';
    stream.on('data', (c) => { if (body.length < 4096) body += c.toString(); });
    stream.on('end', () => {
      setTimeout(() => {
        finish();
        text(stream, `${id}|${stream.session.__id}|${stream.id}`);
      }, ms);
    });
    stream.resume();
    return;
  }
  if (path === '/early-upload') {
    if (method !== 'POST' || earlyUpload) {
      stream.respond({ ':status': 409 });
      stream.end();
      return;
    }
    earlyUpload = { stream, sessionId: stream.session.__id, streamId: stream.id,
      bytes: 0, sent: false, code: null, closed: [] };
    stream.once('close', () => {
      earlyUpload.code = stream.rstCode;
      for (const callback of earlyUpload.closed) callback();
      earlyUpload.closed = [];
    });
    stream.on('data', chunk => {
      earlyUpload.bytes += chunk.length;
      finishEarly();
    });
    return;
  }
  if (path === '/early-sibling') {
    earlySibling = stream;
    finishEarly();
    return;
  }
  if (path === '/early-closed' && earlyUpload) {
    const report = () => text(stream, `${earlyUpload.sessionId}|${earlyUpload.bytes}|${earlyUpload.code}|${stream.session.__id}|${Number(stream.id > earlyUpload.streamId)}`);
    if (earlyUpload.code === null) earlyUpload.closed.push(report);
    else report();
    return;
  }
  if (path === '/early-stats') {
    text(stream, `${earlyUpload?.sessionId}|${earlyUpload?.bytes}|${stream.session.__id}`);
    return;
  }
  if (archiveRedirect(stream, headers)) return;
  if (path.startsWith('/redirect-calendar?')) {
    finish();
    if (method === 'GET' && (flags & NGHTTP2_FLAG_END_STREAM) &&
        headers.accept === 'text/plain') {
      if (path === '/redirect-calendar?edition=old' && calendarSession === undefined) {
        calendarSession = stream.session.__id;
        stream.respond({ ':status': 302, location: '?edition=new&time=09:30&label=oak%20desk' });
        stream.end();
        return;
      }
      if (path === '/redirect-calendar?edition=new&time=09:30&label=oak%20desk' &&
          stream.session.__id === calendarSession) {
        text(stream, 'updated calendar: verified query on the same session');
        return;
      }
    }
    stream.respond({ ':status': 400 });
    stream.end();
    return;
  }
  if (path === '/saved-oak') {
    finish();
    if (method === 'GET' && (flags & NGHTTP2_FLAG_END_STREAM) &&
        savePosts === 1 && savedSession === stream.session.__id) {
      text(stream, 'Oak saved once on this HTTP/2 session');
    } else {
      stream.respond({ ':status': 404 }, { endStream: true });
    }
    return;
  }
  if (path === '/save-oak') {
    let received = '';
    let size = 0;
    stream.on('data', (chunk) => {
      size += chunk.length;
      if (size <= 64) received += chunk.toString();
    });
    stream.on('end', () => {
      finish();
      savePosts++;
      if (method === 'POST' && savePosts === 1 && size === 15 &&
          received === '{"title":"Oak"}' && headers['content-type'] === 'application/json') {
        savedSession = stream.session.__id;
        stream.respond({ ':status': 204 }, { endStream: true });
        return;
      }
      stream.respond({ ':status': 400 }, { endStream: true });
    });
    return;
  }
  if (path === '/create-receipt' || path === '/receipts/7') {
    let size = 0;
    let sample = '';
    stream.on('data', (chunk) => {
      size += chunk.length;
      if (size <= 64) sample += chunk.toString();
    });
    stream.on('end', () => {
      finish();
      if (path === '/create-receipt') {
        receiptPosts++;
        if (method === 'POST' && sample === '{"title":"Oak"}' &&
            size === 15 && headers['content-length'] === '15' &&
            headers['content-type'] === 'application/json' &&
            headers.accept === 'text/plain' && receiptPosts === 1) {
          receiptSubmit = { session: stream.session, id: stream.id };
          stream.respond({ ':status': 303, location: '/receipts/7', 'content-length': '0' });
          stream.end();
          return;
        }
      } else {
        receiptGets++;
        if (method === 'GET' && size === 0 && headers['content-type'] === undefined &&
            headers['content-length'] === undefined && headers.accept === 'text/plain' &&
            receiptPosts === 1 && receiptGets === 1 && receiptSubmit &&
            stream.session === receiptSubmit.session && stream.id > receiptSubmit.id) {
          stream.respond({
            ':status': 200, 'content-type': 'text/plain',
            'x-fixture-stream': String(stream.id),
            'x-original-stream': String(receiptSubmit.id),
          });
          stream.end('receipt 7: one POST, one GET');
          return;
        }
      }
      stream.respond({ ':status': 400 });
      stream.end();
    });
    return;
  }
  if (path === '/submit-draft' || path === '/drafts/42') {
    const expected = Buffer.from('{"title":"Maple"}');
    let size = 0;
    const pieces = [];
    stream.on('data', chunk => {
      size += chunk.length;
      if (size <= expected.length) pieces.push(chunk);
    });
    stream.on('end', () => {
      finish();
      const valid = method === 'POST' && size === expected.length &&
        headers['content-length'] === String(expected.length) &&
        headers['content-type'] === 'application/json' &&
        headers.accept === 'text/plain' && Buffer.concat(pieces).equals(expected);
      if (valid && path === '/submit-draft' && !draftSource) {
        draftSource = { session: stream.session.__id, stream: stream.id };
        stream.respond({ ':status': 307, location: '/drafts/42' }, { endStream: true });
        return;
      }
      if (path === '/drafts/42') {
        draftDestinationCount++;
        if (valid && draftDestinationCount === 1 && draftSource &&
            stream.session.__id === draftSource.session && stream.id === draftSource.stream + 2) {
          stream.respond({
            ':status': 201, 'content-type': 'text/plain',
            'x-original-stream': String(draftSource.stream),
            'x-fixture-stream': String(stream.id),
          });
          stream.end('draft 42: exact POST on both streams');
          return;
        }
      }
      stream.respond({ ':status': 400 }, { endStream: true });
    });
    return;
  }
  if (conditionalWrite(path, method, headers, stream, (status, body, etag, fields = {}) => {
    finish();
    stream.respond({
      ':status': status, 'content-length': Buffer.byteLength(body),
      'content-type': 'application/json', etag,
      'x-fixture-connection': String(stream.session.__id),
      'x-fixture-protocol': stream.session.alpnProtocol,
      ...fields,
    });
    stream.end(body);
  })) return;
  if (path === '/catalog-edit/9' || path === '/catalog-edit/10') {
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      finish();
      const saved = editableCatalog.get(path);
      const body = Buffer.concat(parts);
      const response = (status, value) => {
        stream.respond({
          ':status': status, 'x-fixture-session': String(stream.session.__id),
          'x-fixture-stream': String(stream.id),
        });
        stream.end(value);
      };
      if (method === 'GET' && body.length === 0) {
        return response(saved ? 200 : 404, saved ? JSON.stringify(saved) : '');
      }
      const patch = Buffer.from('{"title":"Revised"}');
      if (method === 'PATCH' && saved && body.equals(patch) &&
          headers['content-type'] === 'application/json' &&
          headers['content-length'] === String(patch.length)) {
        saved.title = 'Revised';
        return response(200, JSON.stringify(saved));
      }
      if (method === 'DELETE' && saved && body.length === 0 &&
          (flags & NGHTTP2_FLAG_END_STREAM) && headers.accept === 'text/plain' &&
          headers['content-type'] === undefined && headers['content-length'] === undefined) {
        editableCatalog.delete(path);
        return response(204);
      }
      return response(400, 'unexpected edit request');
    });
    return;
  }
  if (path === '/catalog-replacement/7' || path === '/catalog-replacement/8') {
    if (method === 'GET') {
      finish();
      const saved = replacements.get(path);
      stream.respond({
        ':status': saved ? 200 : 404,
        'content-type': 'application/json',
        'x-fixture-session': String(stream.session.__id),
        'x-fixture-stream': String(stream.id),
      });
      stream.end(saved);
      return;
    }
    const expected = Buffer.from('{"title":"Atlas 2"}');
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      finish();
      const body = Buffer.concat(parts);
      const valid = method === 'PUT' && headers['content-length'] === String(expected.length) &&
        headers['content-type'] === 'application/json' && headers.accept === 'text/plain' &&
        body.equals(expected);
      stream.respond({
        ':status': valid ? 200 : 400,
        'x-fixture-session': String(stream.session.__id),
        'x-fixture-stream': String(stream.id),
      });
      if (valid) replacements.set(path, body);
      stream.end(valid ? 'replaced Atlas 2' : 'unexpected replacement');
    });
    return;
  }
  if (path === '/exports/7/start') {
    let size = 0;
    stream.on('data', chunk => { size += chunk.length; });
    stream.on('end', () => {
      finish();
      const valid = method === 'POST' && (flags & NGHTTP2_FLAG_END_STREAM) &&
        headers['content-length'] === '0' && headers['content-type'] === undefined &&
        headers.accept === 'text/plain' && size === 0;
      stream.respond({
        ':status': valid ? 202 : 400,
        'x-fixture-session': String(stream.session.__id),
        'x-fixture-stream': String(stream.id),
      });
      stream.end(valid ? 'export 7 queued' : 'unexpected export request');
    });
    return;
  }
  if (path === '/empty-upload') {
    let size = 0;
    stream.on('data', chunk => { size += chunk.length; });
    stream.on('end', () => {
      finish();
      if (method !== 'POST' || headers['content-length'] !== '0' || size !== 0) {
        stream.respond({ ':status': 400 });
        stream.end();
        return;
      }
      stream.respond({ ':status': 201, 'content-type': 'text/plain' });
      stream.end('received empty upload');
    });
    return;
  }
  if (path === '/echo-size') {
    let len = 0; let first = -1; let last = -1;
    stream.on('data', (c) => {
      if (first < 0 && c.length) first = c[0];
      if (c.length) last = c[c.length - 1];
      len += c.length;
    });
    stream.on('end', () => {
      finish();
      text(stream, `${len}|${first}|${last}`);
    });
    return;
  }
  if (path.startsWith('/large')) {
    const url = new URL(path, 'https://x');
    const size = Number(url.searchParams.get('size') || '100000');
    if (stream.destroyed || stream.closed) return;
    stream.respond({ ':status': 200, 'content-type': 'application/octet-stream' });
    let sent = 0;
    const pump = () => {
      while (sent < size) {
        const n = Math.min(16384, size - sent);
        const buf = Buffer.alloc(n);
        for (let j = 0; j < n; j++) buf[j] = (sent + j) % 251;
        sent += n;
        if (!stream.write(buf)) {
          stream.once('drain', pump);
          return;
        }
      }
      finish();
      stream.end();
    };
    pump();
    return;
  }
  if (path === '/ok') {
    finish();
    text(stream, 'ok');
    return;
  }
  if (path === '/sections') {
    const session = stream.session;
    stream.additionalHeaders({ ':status': 103, link: '</catalog.css>; rel=preload' });
    stream.respond({
      ':status': 200, 'content-type': 'text/plain', 'content-length': '5',
      'x-edition': 'published', 'x-fixture-session': String(session.__id),
      'x-fixture-stream': String(stream.id),
    }, { waitForTrailers: true });
    stream.once('wantTrailers', () => {
      stream.sendTrailers({ 'x-edition': 'completed' });
      session.__catalogTrailersSent = true;
    });
    stream.end('books');
    return;
  }
  if (path === '/sections-completed') {
    const session = stream.session;
    stream.respond({
      ':status': 200, 'content-type': 'text/plain',
      'x-fixture-session': String(session.__id), 'x-fixture-stream': String(stream.id),
    });
    stream.end(session.__catalogTrailersSent ? 'trailers sent' : 'no trailers');
    return;
  }
  if (path === '/capabilities-old' || path === '/capabilities-alias') {
    finish();
    const first = path === '/capabilities-old';
    const valid = method === 'OPTIONS' && (flags & NGHTTP2_FLAG_END_STREAM) &&
      (first ? !stream.session.__optionsAliasDepth : stream.session.__optionsAliasDepth === 1);
    if (valid) stream.session.__optionsAliasDepth = first ? 1 : 2;
    stream.respond({
      ':status': valid ? (first ? 301 : 302) : 405,
      ...(valid ? { location: first ? '/capabilities-alias' : '/capabilities' } : { allow: 'OPTIONS' }),
      'content-length': '0',
    }, { endStream: true });
    return;
  }
  if (path === '/capabilities') {
    finish();
    const valid = method === 'OPTIONS' && (flags & NGHTTP2_FLAG_END_STREAM);
    const aliasCount = stream.session.__optionsAliasDepth;
    delete stream.session.__optionsAliasDepth;
    stream.respond({
      ':status': valid ? 204 : 400,
      allow: 'GET, HEAD, OPTIONS',
      ...(aliasCount ? { 'x-capability-alias-count': String(aliasCount) } : {}),
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: true });
    return;
  }
  if (path === '/localized-catalog') {
    finish();
    const localized = (method === 'GET' || method === 'HEAD') &&
      headers['accept-language'] === 'fr-CA';
    const unchanged = localized && headers['if-none-match'] === '"fr-1"';
    const body = localized ? 'Livres' : 'unexpected language';
    const noBody = unchanged || method === 'HEAD';
    stream.respond({
      ':status': unchanged ? 304 : localized ? 200 : 400,
      'content-length': String(Buffer.byteLength(body)),
      etag: '"fr-1"',
      'content-language': 'fr-CA', vary: 'Accept-Language',
      'x-localized-method': method,
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: noBody });
    if (!noBody) stream.end(body);
    return;
  }
  if (path === '/resume-catalog') {
    finish();
    const tag = headers['if-range'];
    const rawRange = headers.range;
    const range = rawRange?.replace(/^bytes=/i, 'bytes=');
    const suffix = range === 'bytes=-4';
    const valid = method === 'GET' && (range === 'bytes=4-' || suffix) &&
      (tag === '"current"' || tag === '"older"');
    const partial = valid && tag === '"current"';
    stream.respond({
      ':status': !valid ? 400 : partial ? 206 : 200,
      etag: '"current"',
      ...(rawRange === undefined ? {} : { 'x-fixture-range': rawRange }),
      ...(partial ? { 'content-range': suffix ? 'bytes 6-9/10' : 'bytes 4-9/10' } : {}),
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    });
    stream.end(!valid ? 'unexpected resume request' : partial ? (suffix ? '6789' : '456789') : '0123456789');
    return;
  }
  if (path === '/range-catalog' || path === '/range-catalog-full') {
    finish();
    const rawRange = path === '/range-catalog' ? headers.range : undefined;
    const range = rawRange?.replace(/^bytes=/i, 'bytes=');
    const span = range === 'bytes=2-4' ? '2-4' : range === 'bytes=4-' ? '4-9' : range === 'bytes=-4' ? '6-9' : null;
    stream.respond({
      ':status': span ? 206 : 200,
      ...(rawRange === undefined ? {} : { 'x-fixture-range': rawRange }),
      ...(span ? { 'content-range': `bytes ${span}/10` } : {}),
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    });
    stream.end(span === '2-4' ? '234' : span === '4-9' ? '456789' : span === '6-9' ? '6789' : '0123456789');
    return;
  }
  if (path === '/paired-catalog') {
    const tag = '"books-v2"';
    const date = 'Tue, 15 Dec 2026 10:00:00 GMT';
    const old = 'Mon, 14 Dec 2026 10:00:00 GMT';
    const none = headers['if-none-match'];
    const since = headers['if-modified-since'];
    const initial = method === 'GET' && none === undefined && since === undefined;
    const unchanged = method === 'GET' && none === tag && since === old;
    const changed = method === 'HEAD' && none === '"books-v1"' && since === date;
    const valid = initial || unchanged || changed;
    finish();
    stream.respond({
      ':status': unchanged ? 304 : valid ? 200 : 400,
      'content-length': valid ? '5' : '0',
      etag: tag, 'last-modified': date,
      'x-validated-pair': unchanged ? 'matching-etag' : changed ? 'stale-etag' : 'none',
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: !initial });
    if (initial) stream.end('books');
    return;
  }
  if (path === '/dated-catalog') {
    const modified = 'Tue, 15 Dec 2026 10:00:00 GMT';
    const older = 'Mon, 14 Dec 2026 10:00:00 GMT';
    const requested = headers['if-modified-since'];
    const matched = requested === modified;
    const noBody = matched || method === 'HEAD';
    finish();
    stream.respond({
      ':status': matched ? 304 : 200,
      'last-modified': modified, 'content-length': '5',
      'x-date-case': matched ? 'current' : requested === older ? 'older' : 'other',
      'x-fixture-method': method,
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: noBody });
    if (!noBody) stream.end('books');
    return;
  }
  if (path === '/conditional-catalog') {
    const tag = '"books-v1"';
    const matched = headers['if-none-match'] === tag;
    const noBody = matched || method === 'HEAD';
    finish();
    stream.respond({
      ':status': matched ? 304 : 200, 'content-length': '5', etag: tag,
      'x-fixture-method': method,
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: noBody });
    if (!noBody) stream.end('books');
    return;
  }
  if (path === '/head-catalog') {
    const head = method === 'HEAD';
    finish();
    stream.respond({
      ':status': 200, 'content-type': 'text/plain', 'content-length': '5',
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
    }, { endStream: head });
    if (!head) stream.end('books');
    return;
  }
  if (path === '/head-ok') {
    finish();
    if (method === 'HEAD') {
      try {
        stream.respond({ ':status': 200 });
        stream.end();
      } catch (_) {}
      return;
    }
    text(stream, 'head only');
    return;
  }
  if (path === '/theme-save-and-view' || path === '/theme-catalog-after-save') {
    const session = stream.session;
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      finish();
      const body = Buffer.concat(parts);
      if (path === '/theme-save-and-view' && method === 'POST' && stream.id === 3 &&
          headers.cookie === 'theme=light' && headers['content-type'] === 'application/json' &&
          body.equals(Buffer.from('{"theme":"dark"}'))) {
        session.__themeSaveStream = stream.id;
        stream.respond({
          ':status': 303, location: '/theme-catalog-after-save',
          'set-cookie': 'theme=dark; Path=/',
        });
        stream.end();
      } else if (path === '/theme-catalog-after-save' && method === 'GET' && stream.id === 5 &&
                 session.__themeSaveStream === 3 && headers.cookie === 'theme=dark' &&
                 headers['content-type'] === undefined && body.length === 0) {
        stream.respond({
          ':status': 200, 'x-fixture-session': String(session.__id),
          'x-fixture-stream': String(stream.id), 'x-save-stream': String(session.__themeSaveStream),
        });
        stream.end('dark catalog after save');
      } else {
        stream.respond({ ':status': 400 });
        stream.end('unexpected preference redirect request');
      }
    });
    return;
  }
  if (path === '/theme-reset' || path === '/theme-default') {
    finish();
    const reset = path === '/theme-reset';
    const ok = method === 'GET' && (reset ? headers.cookie === 'theme=light' : headers.cookie === undefined);
    stream.respond({
      ':status': ok ? 200 : 400,
      'x-fixture-session': String(stream.session.__id),
      ...(reset && ok ? { 'set-cookie': 'theme=; Path=/; Max-Age=0' } : {}),
    });
    stream.end(ok ? reset ? 'reset' : 'default catalog' : 'unexpected theme');
    return;
  }
  if (path === '/theme-preference' || path === '/theme-catalog') {
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      finish();
      const setting = path === '/theme-preference';
      const body = Buffer.concat(parts);
      const initial = setting && method === 'GET' && headers.cookie === undefined && body.length === 0;
      const change = setting && method === 'POST' && headers.cookie === 'theme=light' &&
        headers['content-type'] === 'application/json' && body.equals(Buffer.from('{"theme":"dark"}'));
      const theme = !setting && method === 'GET' && body.length === 0 &&
        ['theme=light', 'theme=dark'].includes(headers.cookie) ? headers.cookie.split('=')[1] : null;
      const valid = initial || change || theme !== null;
      stream.respond({
        ':status': valid ? 200 : 400,
        'x-fixture-session': String(stream.session.__id),
        'x-fixture-stream': String(stream.id),
        ...(initial || change ? { 'set-cookie': change ? 'theme=dark; Path=/' : 'theme=light; Path=/' } : {}),
      });
      stream.end(valid ? initial || change ? 'preference saved' : theme + ' catalog' : 'unexpected preference');
    });
    return;
  }
  if (path === '/set-cookie') {
    finish();
    if (stream.destroyed || stream.closed) return;
    try {
      stream.respond({
        ':status': 200,
        'content-type': 'text/plain',
        'set-cookie': 'a=b; Path=/',
      });
      stream.end('cookie');
    } catch (_) {}
    return;
  }
  if (path === '/cookie-upload') {
    let len = 0;
    stream.on('data', (c) => { len += c.length; });
    stream.on('end', () => {
      finish();
      if (stream.destroyed || stream.closed) return;
      try {
        stream.respond({
          ':status': 200,
          'content-type': 'text/plain',
          'set-cookie': 'up=1; Path=/',
        });
        stream.end(String(len));
      } catch (_) {}
    });
    return;
  }
  stream.on('data', () => {});
  stream.on('end', () => { finish(); text(stream, 'hello'); });
});
server.listen(0, '127.0.0.1', () => {
  fs.writeFileSync(portPath, String(server.address().port), 'utf8');
});
process.on('SIGTERM', () => server.close(() => process.exit(0)));
