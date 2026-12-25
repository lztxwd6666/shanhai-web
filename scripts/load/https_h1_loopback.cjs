const extendedPreferences = require("./extended_preferences_fixture.cjs")();
const protectedUpload = require("./protected_upload_fixture.cjs")();
const conditionalWrite = require("./conditional_write_fixture.cjs")();
const exchangeReport = require("./client_exchange_report.cjs")();
const clientReport = require("./client_report_stream.cjs")();
const scopedCookie = require("./scoped_cookie_fixture.cjs");
const coldUpload = require("./cold_upload_fixture.cjs")();
const streamEdit = require("./stream_edit_fixture.cjs")();
const poolBarrier = require("./h1_pool_barrier.cjs")();
const fs = require('node:fs');
const https = require('node:https');

const [keyPath, certPath, configPath, alpnMode] = process.argv.slice(2);
let handshakes = 0;
const metadataAliasSockets = new WeakSet();
const spellingAliasSockets = new WeakSet();
const resetCatalogForms = new Map();
let requests = 0;
let replacement;
let retiringUploadSocket;
const bufferedIdleCatalog = new Map();
let editableCatalog = { title: 'Original', edition: 2 };
const pumpSeen = new Set();
const pumpWaiters = new Map();
let warmUnknownUploads = 0;
let releaseSseClose;
let sseCloseRequests = 0;
const server = https.createServer({
  key: fs.readFileSync(keyPath),
  cert: fs.readFileSync(certPath),
  ALPNProtocols: alpnMode === 'no-alpn' ? [] : ['http/1.1'],
}, (req, res) => {
  requests++;
  const idleRoute = /^\/buffered-idle\/(quiet|retire)\/(seed|close|save|readback)$/.exec(req.url);
  if (idleRoute) {
    const [, mode, action] = idleRoute;
    const state = bufferedIdleCatalog.get(mode);
    const reply = (status, body) => res.writeHead(status, {
      'Content-Length': Buffer.byteLength(body),
      'X-Fixture-Connection': String(req.socket.remotePort),
    }).end(body);
    if (req.method === 'GET' && action === 'seed' && !state) {
      bufferedIdleCatalog.set(mode, { seed: req.socket, retired: false, posts: 0 });
      reply(200, 'catalog ready');
    } else if (req.method === 'GET' && action === 'close' && mode === 'retire' &&
        state && state.seed !== req.socket && !state.retired) {
      state.seed.end(() => {
        state.retired = true;
        reply(200, 'idle catalog connection closed');
      });
    } else if (req.method === 'POST' && action === 'save' && state) {
      state.posts++;
      const parts = [];
      req.on('data', piece => parts.push(piece));
      req.on('end', () => {
        const body = Buffer.concat(parts).toString();
        const valid = state.posts === 1 && body === 'title=Oak' &&
          req.headers['content-type'] === 'text/plain' &&
          req.headers['content-length'] === '9' &&
          (mode === 'retire' ? state.retired && state.seed !== req.socket : state.seed === req.socket);
        if (valid) {
          state.saved = body;
          state.savedSocket = req.socket;
        }
        reply(valid ? 201 : 400, valid ? 'catalog saved' : 'unexpected save');
      });
    } else if (req.method === 'GET' && action === 'readback' &&
        state?.posts === 1 && state.savedSocket === req.socket) {
      reply(200, state.saved);
    } else {
      reply(400, 'unexpected catalog request');
    }
    return;
  }
  if (protectedUpload(req.url, req.method, req.headers, req, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername,
    connection: req.socket.remotePort, proxied: false,
  }, (status, body, fields) =>
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body), ...fields }).end(body)
  )) return;
  if (req.url === '/reset-form/buffered' || req.url === '/reset-form/streamed') {
    const fields = { 'X-Fixture-Connection': String(req.socket.remotePort) };
    if (req.method === 'GET') {
      const body = resetCatalogForms.get(req.url) || 'unsaved';
      res.writeHead(200, { 'Content-Length': Buffer.byteLength(body), ...fields }).end(body);
      return;
    }
    const parts = [];
    req.on('data', part => parts.push(part));
    req.on('end', () => {
      const body = Buffer.concat(parts).toString();
      const valid = req.method === 'POST' && !resetCatalogForms.has(req.url) &&
        body === 'title=Oak' && req.headers['content-length'] === '9' &&
        req.headers['content-type'] === 'application/x-www-form-urlencoded';
      if (!valid) {
        res.writeHead(400, { 'Content-Length': '0', ...fields }).end();
        return;
      }
      resetCatalogForms.set(req.url, body);
      // HTTP/1.1's empty chunked message is the entire 205 response content.
      // Node writes the terminal zero chunk; there are no data chunks.
      res.writeHead(205, { 'Transfer-Encoding': 'chunked', ...fields }).end();
    });
    return;
  }
  if (extendedPreferences(req.url, req.method, req.headers, req, (status, body, fields) => {
    res.writeHead(status, {
      'Content-Length': Buffer.byteLength(body),
      'X-Fixture-Protocol': req.socket.alpnProtocol,
      'X-Fixture-Connection': String(req.socket.remotePort),
      ...fields,
    }).end(body);
  })) return;
  if (req.url === '/archive-reference/case-start') {
    if (req.method !== 'GET' || req.socket.servername !== 'localhost' ||
        req.headers.host !== `localhost:${req.socket.localPort}` ||
        req.headers['x-request-id'] !== 'catalog.edition-42') {
      res.writeHead(400, { 'Content-Length': '0' }).end();
      return;
    }
    spellingAliasSockets.add(req.socket);
    res.writeHead(302, {
      Location: `https://${req.headers.host.toUpperCase()}/archive-reference/case-result`,
      'Content-Length': '0',
    }).end();
    return;
  }
  if (req.url === '/archive-reference/case-result' || req.url === '/archive-reference/case-followup') {
    const receipt = req.url.endsWith('/case-result');
    const host = req.headers.host;
    const exactId = req.headers['x-request-id'] === 'catalog.edition-42';
    const valid = req.method === 'GET' && spellingAliasSockets.has(req.socket) &&
      req.socket.servername === 'localhost' && exactId &&
      (receipt ? host === host.toUpperCase() : host === host.toLowerCase());
    const body = valid ? 'catalog.edition-42' : 'unexpected spelling receipt';
    res.writeHead(valid ? 200 : 409, {
      'Content-Length': Buffer.byteLength(body),
      'X-Fixture-Host': host,
      'X-Fixture-SNI': req.socket.servername || 'none',
      'X-Fixture-Connection': String(req.socket.remotePort),
    }).end(body);
    return;
  }
  if (req.url === '/metadata-alias' || req.url === '/metadata-book') {
    const isAlias = req.url === '/metadata-alias';
    if (isAlias) metadataAliasSockets.add(req.socket);
    res.writeHead(isAlias ? 303 : 200, {
      ...(isAlias ? { Location: '/metadata-book' } : {}),
      'Content-Length': isAlias ? '0' : '5',
      'X-Fixture-Method': req.method,
      'X-Fixture-Session': String(req.socket.remotePort),
      'X-Fixture-Alpn': req.socket.alpnProtocol,
      'X-Metadata-Alias-Same-Socket': metadataAliasSockets.has(req.socket) ? 'yes' : 'no',
    }).end(isAlias ? '' : 'books');
    return;
  }
  if (req.url === '/sse-close-observed') {
    const release = releaseSseClose;
    if (req.method !== 'GET' || !release) {
      res.writeHead(400, { 'Content-Length': '0' }).end();
      return;
    }
    releaseSseClose = undefined;
    const receipt = 'first SSE event observed';
    res.writeHead(200, { 'Content-Length': Buffer.byteLength(receipt) }).end(receipt);
    release();
    return;
  }
  if (req.url === '/sse-close') {
    const previous = req.headers['last-event-id'];
    if (req.method !== 'GET' || req.socket.alpnProtocol !== 'http/1.1' ||
        req.socket.servername !== 'localhost' || req.headers.accept !== 'text/event-stream' ||
        !((sseCloseRequests === 0 && previous === undefined) ||
          (sseCloseRequests === 1 && previous === 'edition-2'))) {
      res.writeHead(400, { 'Content-Length': '0' }).end();
      return;
    }
    sseCloseRequests++;
    res.useChunkedEncodingByDefault = false;
    res.writeHead(200, { 'Content-Type': 'text/event-stream', Connection: 'close' });
    if (previous) {
      res.write('id: edition-3\ndata: resumed');
      res.end(' report\n\n');
    } else {
      releaseSseClose = () => res.end('id: edition-2\ndata: second report\n\n');
      res.write('id: edition-1\ndata: first report\n\n');
    }
    return;
  }
  if (conditionalWrite(req.url, req.method, req.headers, req, (status, body, etag, fields = {}) => {
    res.writeHead(status, {
      'Content-Length': Buffer.byteLength(body), 'Content-Type': 'application/json',
      'ETag': etag, 'X-Fixture-Connection': String(req.socket.remotePort),
      'X-Fixture-Protocol': req.socket.alpnProtocol || 'none',
      ...fields,
    }).end(body);
  })) return;
  if (scopedCookie(req.url, req.headers, (text, fields) => {
    res.writeHead(200, { 'content-length': Buffer.byteLength(text), ...fields });
    res.end(text);
  })) return;
  if (coldUpload(req.url, req.method, req.headers, req, String(req.socket.remotePort), req.socket.alpnProtocol, (status, body, headers = {}) => {
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body), ...headers });
    res.end(body);
  })) return;

  if (exchangeReport(req.url, req.method, req.headers, req, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername,
  }, (status, body) => res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) }).end(body),
  (fields, first, second, closeDelimited) => {
    if (closeDelimited) res.useChunkedEncodingByDefault = false;
    res.writeHead(200, fields);
    res.write(first);
    return () => {
      if (!closeDelimited) res.addTrailers({ 'X-Report-Complete': 'yes' });
      res.end(second);
    };
  })) return;

  if (clientReport(req.url, req.method, req.headers, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername, proxied: false,
  }, (status, body) => res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) }).end(body),
  (fields, first, second, mode) => {
    if (mode === "tls-close") res.useChunkedEncodingByDefault = false;
    res.writeHead(200, fields);
    res.write(first);
    return () => {
      if (mode === 'chunked') res.addTrailers({ 'X-Report-Complete': 'yes' });
      res.end(second);
    };
  })) return;

  if (streamEdit(req.url, req.method, req.headers, req, (status, body) => {
    res.writeHead(status, {
      'Content-Length': Buffer.byteLength(body),
      'X-Fixture-Protocol': req.socket.alpnProtocol,
    });
    res.end(body);
  })) return;

  if (req.url === '/zero-upload-receipt') {
    let bytes = 0;
    req.on('data', chunk => bytes += chunk.length);
    req.on('end', () => {
      const valid = req.method === 'POST' && req.headers['content-length'] === '0' &&
        req.headers['transfer-encoding'] === undefined && bytes === 0 &&
        req.socket.alpnProtocol === 'http/1.1';
      const receipt = valid ? 'empty upload accepted' : 'unexpected upload';
      res.writeHead(valid ? 202 : 400, {
        'Content-Length': Buffer.byteLength(receipt),
        'X-Fixture-Protocol': req.socket.alpnProtocol,
      });
      res.end(receipt);
    });
    return;
  }
  if (req.url.startsWith('/pump-')) {
    const target = new URL(req.url, 'https://localhost');
    const mode = target.searchParams.get('mode');
    if (!['fixed', 'chunked', 'empty', 'eof', 'reuse', 'idle-retire', 'warm-unknown'].includes(mode)) {
      res.writeHead(404).end();
      return;
    }
    if (target.pathname === '/pump-retire-idle' && mode === 'idle-retire' && retiringUploadSocket) {
      const retiring = retiringUploadSocket;
      retiringUploadSocket = undefined;
      retiring.end(() => {
        const body = 'idle connection closed normally';
        res.writeHead(200, { 'Content-Length': Buffer.byteLength(body) });
        res.end(body);
      });
      return;
    }
    if (target.pathname === '/pump-jar') {
      const initial = req.headers.cookie === undefined;
      if (initial && mode === 'idle-retire') retiringUploadSocket = req.socket;
      const dark = req.headers.cookie === 'theme=dark';
      const body = initial ? 'light preference saved' : dark ? 'dark preference retained' : 'unexpected preference';
      res.writeHead(initial || dark ? 200 : 400, {
        'Content-Length': Buffer.byteLength(body),
        'X-Fixture-Socket': String(req.socket.remotePort),
        ...(mode === 'warm-unknown' ? { 'X-Fixture-Upload-Count': String(warmUnknownUploads) } : {}),
        ...(initial ? { 'Set-Cookie': 'theme=light; Path=/' } : {}),
      });
      res.end(body);
      return;
    }
    if (target.pathname === '/pump-first-chunk') {
      if (pumpSeen.has(mode)) res.end('first chunk received');
      else pumpWaiters.set(mode, res);
      return;
    }
    if (target.pathname === '/pump-receipt') {
      if (mode === 'warm-unknown') warmUnknownUploads++;
      let body = '';
      req.setEncoding('utf8');
      req.on('data', chunk => {
        body += chunk;
        if (!pumpSeen.has(mode) && body === 'first ') {
          pumpSeen.add(mode);
          const waiter = pumpWaiters.get(mode);
          if (waiter) {
            pumpWaiters.delete(mode);
            waiter.end('first chunk received');
          }
        }
      });
      req.on('end', () => {
        const valid = pumpSeen.has(mode) && req.method === 'POST' &&
          (mode === 'warm-unknown'
            ? req.headers['content-length'] === undefined && req.headers['transfer-encoding'] === 'chunked'
            : req.headers['content-length'] === '12') &&
          req.headers['content-type'] === 'application/octet-stream' &&
          req.headers.cookie === 'theme=light' && req.headers.accept === 'text/plain' &&
          req.headers['accept-encoding'] === 'identity' &&
          body === 'first second' && req.socket.alpnProtocol === 'http/1.1';
        if (!valid) {
          res.writeHead(400, { 'Content-Length': '0' }).end();
          return;
        }
        res.setHeader('Set-Cookie', 'theme=dark; Path=/');
        if (mode === 'empty') {
          res.writeHead(204).end();
        } else if (mode === 'eof') {
          res.useChunkedEncodingByDefault = false;
          res.writeHead(201, { Connection: 'close' });
          res.write('verified ');
          setImmediate(() => res.end('streaming receipt'));
        } else if (mode === 'chunked') {
          res.writeHead(201, { 'Transfer-Encoding': 'chunked', Trailer: 'X-Receipt' });
          res.write('verified ');
          setImmediate(() => {
            res.addTrailers({ 'X-Receipt': 'complete' });
            res.end('streaming receipt');
          });
        } else {
          const receipt = 'verified streaming receipt';
          res.writeHead(201, { 'Content-Length': Buffer.byteLength(receipt), 'X-Fixture-Socket': String(req.socket.remotePort) });
          res.end(receipt);
        }
      });
      return;
    }
  }
  if (poolBarrier(req, res)) return;
  if (req.url === '/paired-catalog') {
    const tag = '"books-v2"';
    const date = 'Tue, 15 Dec 2026 10:00:00 GMT';
    const old = 'Mon, 14 Dec 2026 10:00:00 GMT';
    const none = req.headers['if-none-match'];
    const since = req.headers['if-modified-since'];
    const initial = req.method === 'GET' && none === undefined && since === undefined;
    const unchanged = req.method === 'GET' && none === tag && since === old;
    const changed = req.method === 'HEAD' && none === '"books-v1"' && since === date;
    const valid = initial || unchanged || changed;
    res.writeHead(unchanged ? 304 : valid ? 200 : 400, {
      'Content-Length': valid ? '5' : '0',
      'ETag': tag, 'Last-Modified': date,
      'X-Validated-Pair': unchanged ? 'matching-etag' : changed ? 'stale-etag' : 'none',
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    }).end(initial ? 'books' : undefined);
    return;
  }
  if (req.url === '/dated-catalog') {
    const modified = 'Tue, 15 Dec 2026 10:00:00 GMT';
    const older = 'Mon, 14 Dec 2026 10:00:00 GMT';
    const requested = req.headers['if-modified-since'];
    const matched = requested === modified;
    res.writeHead(matched ? 304 : 200, {
      'Last-Modified': modified,
      'Content-Length': 5,
      'X-Date-Case': matched ? 'current' : requested === older ? 'older' : 'other',
      'X-Loopback-Method': req.method,
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.end(matched || req.method === 'HEAD' ? undefined : 'books');
    return;
  }
  if (req.url === '/chunked-catalog') {
    res.writeHead(200, {
      'Content-Type': 'text/plain',
      'Transfer-Encoding': 'chunked',
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.write('bo');
    res.end('oks');
    return;
  }
  if (req.url === '/theme-preference' || req.url === '/theme-catalog') {
    const parts = [];
    req.on('data', chunk => parts.push(chunk));
    req.on('end', () => {
      const setting = req.url === '/theme-preference';
      const requestBody = Buffer.concat(parts);
      const initial = setting && req.method === 'GET' && req.headers.cookie === undefined && requestBody.length === 0;
      const change = setting && req.method === 'POST' && req.headers.cookie === 'theme=light' &&
        req.headers['content-type'] === 'application/json' && requestBody.equals(Buffer.from('{"theme":"dark"}'));
      const theme = !setting && req.method === 'GET' && requestBody.length === 0 &&
        ['theme=light', 'theme=dark'].includes(req.headers.cookie) ? req.headers.cookie.split('=')[1] : null;
      const valid = initial || change || theme !== null;
      const body = valid ? initial || change ? 'preference saved' : theme + ' catalog' : 'unexpected preference';
      res.writeHead(valid ? 200 : 400, {
        'Content-Length': body.length,
        'X-Loopback-Connection': String(req.socket.remotePort),
        'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
        ...(initial || change ? { 'Set-Cookie': change ? 'theme=dark; Path=/' : 'theme=light; Path=/' } : {}),
      });
      res.end(body);
    });
    return;
  }
  if (req.url === '/catalog-edit/9') {
    const parts = [];
    req.on('data', chunk => parts.push(chunk));
    req.on('end', () => {
      const body = Buffer.concat(parts);
      const response = (status, value = '') => {
        res.writeHead(status, {
          ...(status === 204 ? {} : { 'Content-Length': Buffer.byteLength(value) }),
          'X-Loopback-Connection': String(req.socket.remotePort),
          'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
        });
        res.end(value);
      };
      if (req.method === 'GET' && body.length === 0) {
        return response(editableCatalog ? 200 : 404, editableCatalog ? JSON.stringify(editableCatalog) : '');
      }
      const patch = Buffer.from('{"title":"Revised"}');
      if (req.method === 'PATCH' && editableCatalog && body.equals(patch) &&
          req.headers['content-type'] === 'application/json' &&
          req.headers['content-length'] === String(patch.length)) {
        editableCatalog.title = 'Revised';
        return response(200, JSON.stringify(editableCatalog));
      }
      if (req.method === 'DELETE' && editableCatalog && body.length === 0 &&
          req.headers.accept === 'text/plain' && req.headers['content-type'] === undefined &&
          (req.headers['content-length'] === undefined || req.headers['content-length'] === '0')) {
        editableCatalog = null;
        return response(204);
      }
      return response(400, 'unexpected edit request');
    });
    return;
  }
  if (req.url === '/catalog-replacement/7') {
    if (req.method === 'GET') {
      res.writeHead(replacement ? 200 : 404, {
        'Content-Length': replacement ? replacement.length : 0,
        'Content-Type': 'application/json',
        'X-Loopback-Connection': String(req.socket.remotePort),
        'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
      });
      res.end(replacement);
      return;
    }
    const expected = Buffer.from('{"title":"Atlas 2"}');
    const parts = [];
    req.on('data', chunk => parts.push(chunk));
    req.on('end', () => {
      const valid = req.method === 'PUT' && req.headers['content-length'] === String(expected.length) &&
        req.headers['content-type'] === 'application/json' && req.headers.accept === 'text/plain' &&
        Buffer.concat(parts).equals(expected);
      if (valid) replacement = Buffer.concat(parts);
      const body = valid ? 'replaced Atlas 2' : 'unexpected replacement';
      res.writeHead(valid ? 200 : 400, {
        'Content-Length': body.length,
        'X-Loopback-Connection': String(req.socket.remotePort),
        'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
      });
      res.end(body);
    });
    return;
  }
  if (req.url === '/exports/7/start') {
    let size = 0;
    req.on('data', chunk => { size += chunk.length; });
    req.on('end', () => {
      const valid = req.method === 'POST' && req.headers['content-length'] === '0' &&
        req.headers['content-type'] === undefined && req.headers.accept === 'text/plain' &&
        size === 0;
      const body = valid ? 'export 7 queued' : 'unexpected export request';
      res.writeHead(valid ? 202 : 400, {
        'Content-Length': body.length,
        'X-Loopback-Connection': String(req.socket.remotePort),
        'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
      });
      res.end(body);
    });
    return;
  }
  if (req.url === '/capabilities-old' || req.url === '/capabilities-alias') {
    const first = req.url === '/capabilities-old';
    const valid = req.method === 'OPTIONS' && !req.headers['content-length'] &&
      !req.headers['transfer-encoding'] &&
      (first ? !req.socket.__optionsAliasDepth : req.socket.__optionsAliasDepth === 1);
    if (valid) req.socket.__optionsAliasDepth = first ? 1 : 2;
    res.writeHead(valid ? (first ? 301 : 302) : 405, {
      ...(valid ? { Location: first ? '/capabilities-alias' : '/capabilities' } : { Allow: 'OPTIONS' }),
      'Content-Length': '0',
    }).end();
    return;
  }
  if (req.url === '/capabilities') {
    const valid = req.method === 'OPTIONS' && !req.headers['content-length'] &&
      !req.headers['transfer-encoding'];
    const aliasCount = req.socket.__optionsAliasDepth;
    delete req.socket.__optionsAliasDepth;
    res.writeHead(valid ? 204 : 400, {
      Allow: 'GET, HEAD, OPTIONS',
      ...(aliasCount ? { 'X-Capability-Alias-Count': String(aliasCount) } : {}),
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.end();
    return;
  }
  if (req.url === '/localized-catalog') {
    const localized = (req.method === 'GET' || req.method === 'HEAD') &&
      req.headers['accept-language'] === 'fr-CA';
    const unchanged = localized && req.headers['if-none-match'] === '"fr-1"';
    const body = localized ? 'Livres' : 'unexpected language';
    res.writeHead(unchanged ? 304 : localized ? 200 : 400, {
      'Content-Length': Buffer.byteLength(body),
      ETag: '"fr-1"',
      'Content-Language': 'fr-CA',
      Vary: 'Accept-Language',
      'X-Localized-Method': req.method,
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.end(unchanged || req.method === 'HEAD' ? undefined : body);
    return;
  }
  if (req.url === '/resume-catalog') {
    const tag = req.headers['if-range'];
    const rawRange = req.headers.range;
    const range = rawRange?.replace(/^bytes=/i, 'bytes=');
    const suffix = range === 'bytes=-4';
    const valid = req.method === 'GET' && (range === 'bytes=4-' || suffix) &&
      (tag === '"current"' || tag === '"older"');
    const partial = valid && tag === '"current"';
    const body = !valid ? 'unexpected resume request' : partial ? (suffix ? '6789' : '456789') : '0123456789';
    res.writeHead(!valid ? 400 : partial ? 206 : 200, {
      'Content-Length': body.length, ETag: '"current"',
      ...(rawRange === undefined ? {} : { 'X-Fixture-Range': rawRange }),
      ...(partial ? { 'Content-Range': suffix ? 'bytes 6-9/10' : 'bytes 4-9/10' } : {}),
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.end(body);
    return;
  }
  if (['/theme-reset', '/theme-default'].includes(req.url)) {
    const reset = req.url === '/theme-reset';
    const ok = req.method === 'GET' &&
      (reset ? req.headers.cookie === 'theme=light' : req.headers.cookie === undefined);
    const body = ok ? reset ? 'reset' : 'default catalog' : 'unexpected theme';
    res.writeHead(ok ? 200 : 400, {
      'Content-Length': Buffer.byteLength(body),
      'X-Loopback-Connection': String(req.socket.remotePort),
      ...(reset && ok ? { 'Set-Cookie': 'theme=; Path=/; Max-Age=0' } : {}),
    });
    res.end(body);
    return;
  }
  if (req.url === '/range-catalog') {
    const rawRange = req.headers.range;
    const range = rawRange?.replace(/^bytes=/i, 'bytes=');
    const span = range === 'bytes=2-4' ? '2-4' : range === 'bytes=4-' ? '4-9' : range === 'bytes=-4' ? '6-9' : null;
    const body = span === '2-4' ? '234' : span === '4-9' ? '456789' : span === '6-9' ? '6789' : '0123456789';
    res.writeHead(span ? 206 : 200, {
      'Content-Length': body.length,
      ...(rawRange === undefined ? {} : { 'X-Fixture-Range': rawRange }),
      ...(span ? { 'Content-Range': `bytes ${span}/10` } : {}),
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
    });
    res.end(body);
    return;
  }
  const tag = '"books-v1"';
  const matched = req.headers['if-none-match'] === tag;
  res.writeHead(matched ? 304 : 200, {
    'Content-Length': 5,
    ETag: tag,
    'X-Loopback-Method': req.method,
    'X-Loopback-Connection': String(req.socket.remotePort),
    'X-Loopback-Handshakes': String(handshakes),
    'X-Loopback-Requests': String(requests),
    'X-Loopback-ALPN': req.socket.alpnProtocol || 'none',
  });
  res.end(matched ? undefined : 'books');
});
server.on('secureConnection', () => handshakes++);
server.listen(0, '127.0.0.1', () => {
  fs.writeFileSync(configPath, JSON.stringify({origin: `https://localhost:${server.address().port}`}));
});
