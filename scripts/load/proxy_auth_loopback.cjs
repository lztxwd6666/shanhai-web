const protectedUploadH1 = require("./protected_upload_fixture.cjs")();
const protectedUploadH2 = require("./protected_upload_fixture.cjs")();
const exchangeReport = require("./client_exchange_report.cjs");
const exchangeReportH1 = exchangeReport();
const exchangeReportForward = exchangeReport();
const exchangeReportH2 = exchangeReport();
const clientReport = require("./client_report_stream.cjs")();
const requestId = require("./request_id_loopback.cjs")();
const scopedCookie = require("./scoped_cookie_fixture.cjs");
const poolBarrier = require("./h1_pool_barrier.cjs")();
const http = require('http');
const https = require('https');
const http2 = require('http2');
const net = require('net');
const fs = require('fs');
const [keyPath, certPath, configPath, user, pass, proxyHost = '127.0.0.1', proxyPort = '0', receiptPath] = process.argv.slice(2);
if (proxyHost !== '127.0.0.1' && proxyHost !== '::1') throw new Error('proxy fixture must bind loopback');
const expected = 'Basic ' + Buffer.from(`${user}:${pass}`).toString('base64');
const originBody = (name, req) => `${name}|seen=${req.headers['proxy-authorization'] ? 'yes' : 'no'}`;
const uploadSeen = new Set();
const uploadReady = new Map();
function uploadReply(res, text) {
  res.writeHead(200, { 'Content-Length': Buffer.byteLength(text) });
  res.end(text);
}
function collectTunnelUpload(protocol, unknown, input, headers, method, tunnel, sni, reply) {
  const mode = protocol + (unknown ? "-unknown" : "");
  let text = '';
  input.on('data', chunk => {
    text += chunk.toString();
    if (!uploadSeen.has(mode) && text === 'first ') {
      uploadSeen.add(mode);
      const waiter = uploadReady.get(mode);
      if (waiter) {
        uploadReady.delete(mode);
        uploadReply(waiter, 'first chunk received');
      }
    }
  });
  input.on('end', () => {
    const valid = tunnel !== undefined && sni === 'localhost' && method === 'POST' &&
      headers['proxy-authorization'] === undefined &&
      (unknown
        ? headers['content-length'] === undefined &&
          headers['transfer-encoding'] === (protocol === 'http/1.1' ? 'chunked' : undefined)
        : headers['content-length'] === '12') &&
      headers['content-type'] === 'application/octet-stream' &&
      headers.accept === 'text/plain' && uploadSeen.has(mode) &&
      text === 'first second';
    reply(valid ? 201 : 400, valid ? 'verified tunnel upload' : 'unexpected tunnel upload');
  });
}
const plainUploadFirst = new Set();
const plainUploadWaiter = new Map();
const forwardedUploadPorts = new Set();
const forwardedUploadFirst = new Set();
const forwardedUploadWaiter = new Map();
let bufferedForwardPosts = 0;
let bufferedForwardGets = 0;
let bufferedForwardProxyPeer;
let acceptedForwardPosts = 0;
let acceptedForwardGets = 0;
let acceptedForwardHeads = 0;
let acceptPostPeer;
let acceptGetPeer;
const httpServer = http.createServer((req, res) => {
  if (req.url === '/metadata-alias' || req.url === '/metadata-book') {
    const isAlias = req.url === '/metadata-alias';
    res.writeHead(isAlias ? 303 : 200, {
      ...(isAlias ? { Location: '/metadata-book' } : {}),
      'Content-Length': isAlias ? '0' : '5',
      'X-Fixture-Method': req.method,
      'X-Origin-Proxy-Auth': req.headers['proxy-authorization'] ? 'seen' : 'absent',
    }).end(isAlias ? '' : 'books');
    return;
  }
  if (exchangeReportForward(req.url, req.method, req.headers, req, {
    protocol: 'http/1.1', forwarded: true,
    authority: `127.0.0.1:${httpServer.address().port}`,
    routed: forwardedUploadPorts.has(req.socket.remotePort),
  }, (status, body) => res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) }).end(body),
  (fields, first, second) => {
    res.writeHead(200, fields);
    res.write(first);
    return () => {
      res.addTrailers({ 'X-Report-Complete': 'yes' });
      res.end(second);
    };
  })) return;

  if (req.url === '/client-report/seed' || req.url === '/client-report/preference') {
    const valid = req.method === 'GET' &&
      req.headers.host === `127.0.0.1:${httpServer.address().port}` &&
      req.headers.authorization === undefined && req.headers['proxy-authorization'] === undefined;
    if (!valid) {
      res.writeHead(400, { 'Content-Length': '0' }).end();
      return;
    }
    if (req.url.endsWith('/seed')) {
      const body = 'report preference seeded';
      res.writeHead(200, {
        'Content-Length': Buffer.byteLength(body),
        'Set-Cookie': 'theme=light; Path=/client-report',
      }).end(body);
    } else {
      uploadReply(res, req.headers.cookie || '(none)');
    }
    return;
  }
  if (clientReport(req.url, req.method, req.headers, {
    protocol: 'http/1.1', forwarded: true,
    authority: `127.0.0.1:${httpServer.address().port}`,
    routed: forwardedUploadPorts.has(req.socket.remotePort),
  }, (status, body) => res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) }).end(body),
  (fields, first, second, mode) => {
    res.writeHead(200, fields);
    res.write(first);
    return () => {
      if (mode === 'chunked') res.addTrailers({ 'X-Report-Complete': 'yes' });
      res.end(second);
    };
  })) return;

  if (req.url.startsWith('/buffered-forward/')) {
    const originOnly = req.headers.host === `127.0.0.1:${httpServer.address().port}` &&
      req.headers['proxy-authorization'] === undefined && req.headers.authorization === undefined;
    if (originOnly && req.url === '/buffered-forward/start' && req.method === 'GET') {
      res.writeHead(200, {
        'Set-Cookie': 'theme=light; Path=/buffered-forward',
        'Content-Length': '18',
      }).end('preference started');
      return;
    }
    let body = '';
    req.on('data', part => { body += part.toString(); });
    req.on('end', () => {
      if (req.url === '/buffered-forward/drafts?mode=receipt') {
        bufferedForwardPosts++;
        if (originOnly && bufferedForwardPosts === 1 && req.method === 'POST' &&
            forwardedUploadPorts.has(req.socket.remotePort) && body === '{"title":"Oak"}' &&
            req.headers['content-type'] === 'application/json' &&
            req.headers['content-length'] === '15' &&
            req.headers['transfer-encoding'] === undefined && req.headers.accept === undefined &&
            req.headers.cookie === 'theme=light') {
          res.writeHead(303, {
            Location: '/buffered-forward/receipt',
            'Set-Cookie': 'theme=dark; Path=/buffered-forward',
            'Content-Length': '0',
          }).end();
          return;
        }
      }
      if (req.url === '/buffered-forward/receipt') {
        bufferedForwardGets++;
        if (originOnly && bufferedForwardPosts === 1 && bufferedForwardGets === 1 &&
            req.method === 'GET' && body.length === 0 && req.headers.cookie === 'theme=dark' &&
            req.headers['content-type'] === undefined && req.headers['content-length'] === undefined &&
            req.headers.accept === undefined) {
          uploadReply(res, 'buffered receipt: one POST, one GET');
          return;
        }
      }
      res.writeHead(400, { 'Content-Length': '0' }).end();
    });
    return;
  }

  if (req.url.startsWith('/accept-forward/')) {
    const originOnly = req.headers.host === `127.0.0.1:${httpServer.address().port}` &&
      req.headers['proxy-authorization'] === undefined && req.headers.authorization === undefined &&
      req.headers.cookie === undefined && req.headers.accept === 'text/plain';
    let body = '';
    req.on('data', part => { body += part.toString(); });
    req.on('end', () => {
      if (req.url === '/accept-forward/drafts?mode=receipt' && req.method === 'POST') {
        acceptedForwardPosts++;
        if (originOnly && acceptedForwardPosts === 1 && forwardedUploadPorts.has(req.socket.remotePort) &&
            body === '{"title":"Oak"}' && req.headers['content-type'] === 'application/json' &&
            req.headers['content-length'] === '15' && req.headers['transfer-encoding'] === undefined) {
          res.writeHead(303, { Location: '/accept-forward/receipt', 'Content-Length': '0' }).end();
          return;
        }
      }
      if (req.url === '/accept-forward/receipt' && (req.method === 'GET' || req.method === 'HEAD')) {
        if (req.method === 'GET') acceptedForwardGets++;
        else acceptedForwardHeads++;
        if (originOnly && acceptedForwardPosts === 1 && acceptedForwardGets === 1 &&
            acceptedForwardHeads === (req.method === 'HEAD' ? 1 : 0) && body.length === 0 &&
            req.headers['content-type'] === undefined && req.headers['content-length'] === undefined &&
            req.headers['transfer-encoding'] === undefined) {
          const text = 'negotiated receipt: one POST, one GET';
          res.writeHead(200, {
            'Content-Length': Buffer.byteLength(text), 'Content-Type': 'text/plain',
            'X-Fixture-Accept': req.headers.accept,
          }).end(req.method === 'HEAD' ? '' : text);
          return;
        }
      }
      res.writeHead(400, { 'Content-Length': '0' }).end();
    });
    return;
  }

  if (req.url.startsWith('/scoped-forward/')) {
    const normal = req.headers.host === `127.0.0.1:${httpServer.address().port}` &&
      req.headers['proxy-authorization'] === undefined;
    if (!normal) {
      res.writeHead(400, { 'Content-Length': '0' }).end();
      return;
    }
    if (req.url === '/scoped-forward/catalog/start' && req.method === 'GET') {
      res.writeHead(302, {
        Location: '/scoped-forward/catalog/readback',
        'Set-Cookie': 'theme=light; Path=/scoped-forward/catalog',
        'Content-Length': '0',
      }).end();
      return;
    }
    if (req.method === 'GET' && ['/scoped-forward/catalog/readback', '/scoped-forward/other'].includes(req.url)) {
      uploadReply(res, req.headers.cookie || '(none)');
      return;
    }
  }

  if (scopedCookie(req.url, req.headers, (text, fields) => {
    res.writeHead(200, { 'content-length': Buffer.byteLength(text), ...fields });
    res.end(text);
  })) return;

  const uploadReadyPath = /^\/tunnel-upload-ready-(h1|h2)(-unknown)?$/.exec(req.url);
  if (uploadReadyPath) {
    const mode = (uploadReadyPath[1] === 'h1' ? 'http/1.1' : 'h2') + (uploadReadyPath[2] ?? '');
    if (uploadSeen.has(mode)) uploadReply(res, 'first chunk received');
    else uploadReady.set(mode, res);
    return;
  }
  if (['/forward-upload-ready', '/forward-upload-ready-unknown', '/scoped-forward/upload-ready'].includes(req.url)) {
    const mode = req.url.startsWith('/scoped-forward/') ? 'scoped' : req.url.endsWith('-unknown') ? 'unknown' : 'known';
    if (forwardedUploadFirst.has(mode)) uploadReply(res, 'first forwarded chunk received');
    else forwardedUploadWaiter.set(mode, res);
    return;
  }
  if (['/forward-upload?batch=7', '/forward-upload-unknown?batch=7', '/scoped-forward/catalog/upload?batch=7'].includes(req.url)) {
    const scoped = req.url.startsWith('/scoped-forward/');
    const mode = scoped ? 'scoped' : req.url.startsWith('/forward-upload-unknown') ? 'unknown' : 'known';
    let body = '';
    req.on('data', chunk => {
      body += chunk.toString();
      if (!forwardedUploadFirst.has(mode) && body === 'first ') {
        forwardedUploadFirst.add(mode);
        const waiter = forwardedUploadWaiter.get(mode);
        if (waiter) uploadReply(waiter, 'first forwarded chunk received');
      }
    });
    req.on('end', () => {
      const valid = forwardedUploadFirst.has(mode) && req.method === 'PUT' &&
        forwardedUploadPorts.has(req.socket.remotePort) &&
        req.headers.host === `127.0.0.1:${httpServer.address().port}` &&
        req.headers['proxy-authorization'] === undefined &&
        (mode !== 'known'
          ? req.headers['content-length'] === undefined && req.headers['transfer-encoding'] === 'chunked'
          : req.headers['content-length'] === '12' && req.headers['transfer-encoding'] === undefined) &&
        req.headers['content-type'] === 'application/octet-stream' &&
        req.headers.accept === 'text/plain' && req.headers.cookie === 'theme=light' &&
        body === 'first second';
      const receipt = valid ? 'verified forwarded streaming receipt' : 'unexpected forwarded upload';
      res.writeHead(valid ? 201 : 400, {
        'Content-Length': Buffer.byteLength(receipt),
        ...(valid ? { 'Set-Cookie': scoped ? 'theme=dark; Path=/scoped-forward/catalog' : 'theme=dark; Path=/' } : {}),
      });
      res.end(receipt);
    });
    return;
  }
  if (req.url === '/plain-upload-jar') {
    const initial = req.headers.cookie === undefined;
    const dark = req.headers.cookie === 'theme=dark';
    const body = initial ? 'light preference saved' : dark ? 'dark preference retained' : 'unexpected preference';
    res.writeHead(initial || dark ? 200 : 400, {
      'Content-Length': Buffer.byteLength(body),
      ...(initial ? { 'Set-Cookie': 'theme=light; Path=/' } : {}),
    });
    res.end(body);
    return;
  }
  if (req.url === '/plain-upload-ready' || req.url === '/plain-upload-ready-unknown') {
    const unknown = req.url.endsWith('-unknown');
    if (plainUploadFirst.has(unknown)) uploadReply(res, 'first plain chunk received');
    else plainUploadWaiter.set(unknown, res);
    return;
  }
  if (req.url === '/plain-upload-receipt' || req.url === '/plain-upload-receipt-unknown') {
    const unknown = req.url.endsWith('-unknown');
    let body = '';
    req.on('data', chunk => {
      body += chunk.toString();
      if (!plainUploadFirst.has(unknown) && body === 'first ') {
        plainUploadFirst.add(unknown);
        const waiter = plainUploadWaiter.get(unknown);
        if (waiter) uploadReply(waiter, 'first plain chunk received');
      }
    });
    req.on('end', () => {
      const valid = plainUploadFirst.has(unknown) && req.method === 'PUT' && !req.socket.encrypted &&
        req.httpVersion === '1.1' && (unknown
          ? req.headers['content-length'] === undefined && req.headers['transfer-encoding'] === 'chunked'
          : req.headers['content-length'] === '12' && req.headers['transfer-encoding'] === undefined) &&
        req.headers.cookie === 'theme=light' && req.headers['proxy-authorization'] === undefined &&
        req.headers['content-type'] === 'application/octet-stream' && req.headers.accept === 'text/plain' &&
        body === (unknown ? 'first ' + 'x'.repeat(16384) : 'first second');
      const receipt = valid ? 'verified plain streaming receipt' : 'unexpected upload';
      res.writeHead(valid ? 201 : 400, {
        'Content-Length': Buffer.byteLength(receipt),
        ...(valid ? { 'Set-Cookie': 'theme=dark; Path=/' } : {}),
      });
      res.end(receipt);
    });
    return;
  }
  if (poolBarrier(req, res)) return;
  res.writeHead(200, { 'content-type': 'text/plain', 'content-length': Buffer.byteLength(originBody('forward-ok', req)),
    'x-fixture-origin-host': req.headers.host || 'none' });
  res.end(originBody('forward-ok', req));
});
const putState = new Map();
function putReceipt(protocol, tunnel, method, headers, body) {
  const prior = putState.get(protocol);
  if (tunnel === undefined || headers['proxy-authorization'] !== undefined) return null;
  if (method === 'PUT' && !prior && headers['content-type'] === 'application/json' &&
      body.equals(Buffer.from('{"title":"Oak"}'))) {
    putState.set(protocol, { tunnel, body });
    return 'updated';
  }
  if (method === 'GET' && prior && tunnel > prior.tunnel && body.length === 0) {
    return prior.body.toString();
  }
  return null;
}
const tunnelCatalog = new Map();
function catalogTunnel(protocol, input, headers, method, tunnel, sni, authority, reply) {
  const chunks = [];
  input.on('data', part => chunks.push(part));
  input.on('end', () => {
    const body = Buffer.concat(chunks);
    const existing = tunnelCatalog.get(protocol);
    const next = !existing || tunnel > existing.tunnel;
    const fields = { 'x-fixture-tunnel': String(tunnel), 'x-origin-alpn': protocol };
    if (tunnel === undefined || !next || sni !== 'localhost' ||
        authority !== `localhost:${protocol === 'h2' ? h2Server.address().port : httpsServer.address().port}` ||
        headers['proxy-authorization'] !== undefined || headers['transfer-encoding'] !== undefined) {
      reply(400, 'unexpected tunnel catalog exchange', fields);
      return;
    }
    if (method === 'OPTIONS' && !existing && body.length === 0 && headers['content-length'] === undefined) {
      tunnelCatalog.set(protocol, { step: 'ready', tunnel });
      reply(204, '', { ...fields, allow: 'GET, OPTIONS, POST, PATCH, DELETE' });
    } else if (method === 'POST' && existing?.step === 'ready' && body.length === 0 &&
               headers['content-length'] === '0' && headers['content-type'] === undefined) {
      tunnelCatalog.set(protocol, { step: 'created', tunnel });
      reply(201, 'created catalog draft', fields);
    } else if (method === 'PATCH' && existing?.step === 'created' &&
               headers['content-type'] === 'application/json' &&
               headers['content-length'] === String(body.length) &&
               body.equals(Buffer.from('{"title":"Revised"}'))) {
      tunnelCatalog.set(protocol, { step: 'patched', tunnel });
      reply(200, '{"title":"Revised","edition":2}', fields);
    } else if (method === 'GET' && existing?.step === 'patched' && body.length === 0) {
      tunnelCatalog.set(protocol, { step: 'read', tunnel });
      reply(200, '{"title":"Revised","edition":2}', fields);
    } else if (method === 'DELETE' && existing?.step === 'read' && body.length === 0 &&
               headers['content-length'] === undefined && headers.accept === 'text/plain') {
      tunnelCatalog.set(protocol, { step: 'deleted', tunnel });
      reply(204, '', fields);
    } else if (method === 'GET' && existing?.step === 'deleted' && body.length === 0) {
      tunnelCatalog.set(protocol, { step: 'absent', tunnel });
      reply(404, '', fields);
    } else {
      reply(400, 'unexpected catalog state or request', fields);
    }
  });
}
const httpsServer = https.createServer({
  key: fs.readFileSync(keyPath), cert: fs.readFileSync(certPath),
  ALPNProtocols: ['http/1.1'],
}, (req, res) => {
  if (protectedUploadH1(req.url, req.method, req.headers, req, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(req.socket.remotePort),
  }, (status, body, fields) =>
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body), ...fields }).end(body)
  )) return;
  if (req.url === '/tunnel-upload' || req.url === '/tunnel-upload-unknown') {
    const tunnel = tunnelPorts.get(req.socket.remotePort);
    collectTunnelUpload(req.socket.alpnProtocol, req.url.endsWith('-unknown'), req, req.headers, req.method, tunnel,
      req.socket.servername, (status, body) => {
        res.writeHead(status, {
          'Content-Length': Buffer.byteLength(body),
          'X-Fixture-Tunnel': status === 201 ? 'yes' : 'no',
          'X-Origin-ALPN': req.socket.alpnProtocol,
        });
        res.end(body);
      });
    return;
  }
  if (exchangeReportH1(req.url, req.method, req.headers, req, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(req.socket.remotePort),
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
    protocol: req.socket.alpnProtocol, sni: req.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(req.socket.remotePort),
  }, (status, body) => res.writeHead(status, { 'Content-Length': Buffer.byteLength(body) }).end(body),
  (fields, first, second, mode) => {
    res.writeHead(200, fields);
    res.write(first);
    return () => {
      if (mode === 'chunked') res.addTrailers({ 'X-Report-Complete': 'yes' });
      res.end(second);
    };
  })) return;
  if (requestId(req.url, req.method, req.headers, req, {
    protocol: req.socket.alpnProtocol, sni: req.socket.servername,
    tunnel: tunnelPorts.get(req.socket.remotePort), session: req.socket, proxied: true,
    otherOrigin: `https://localhost:${h2Server.address().port}`,
  }, (status, body, fields) => {
    res.writeHead(status, { 'Content-Length': Buffer.byteLength(body), ...fields });
    res.end(body);
  })) return;
  if (req.url === '/tunnel-catalog') {
    const tunnel = tunnelPorts.get(req.socket.remotePort);
    catalogTunnel(req.socket.alpnProtocol, req, req.headers, req.method, tunnel,
      req.socket.servername, req.headers.host, (status, body, fields) => {
        res.writeHead(status, {
          ...(status === 204 ? {} : { 'Content-Length': Buffer.byteLength(body) }),
          ...fields,
        });
        res.end(body);
      });
    return;
  }
  if (req.url === '/tunnel-put') {
    const tunnel = tunnelPorts.get(req.socket.remotePort);
    const parts = [];
    req.on('data', part => parts.push(part));
    req.on('end', () => {
      const receipt = putReceipt('http/1.1', tunnel, req.method, req.headers, Buffer.concat(parts));
      const text = receipt ?? 'unexpected request';
      res.writeHead(receipt === null ? 400 : 200, {
        'Content-Length': Buffer.byteLength(text), 'X-Fixture-Tunnel': String(tunnel),
      });
      res.end(text);
    });
    return;
  }
  const body = originBody('secure-ok', req);
  res.writeHead(200, { 'content-type': 'text/plain', 'content-length': Buffer.byteLength(body),
    'x-fixture-origin-host': req.headers.host || 'none', 'x-fixture-origin-sni': req.socket.servername || 'none',
    'x-fixture-tunnel': tunnelPorts.has(req.socket.remotePort) ? 'yes' : 'no' });
  res.end(body);
});
const tunnelPorts = new Map();
let acceptedTunnels = 0;
let connectFlowReports = 0;
let redirectStart;
let bufferedSave;
const h2Server = http2.createSecureServer({
  key: fs.readFileSync(keyPath), cert: fs.readFileSync(certPath),
  allowHTTP1: false, settings: { initialWindowSize: 4096 },
});
let nextH2OriginSession = 0;
h2Server.on('session', session => {
  session.__originFixtureSession = ++nextH2OriginSession;
});
h2Server.on('stream', (stream, headers) => {
  const path = headers[':path'];
  if (protectedUploadH2(path, headers[':method'], headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(stream.session.socket.remotePort),
  }, (status, body, fields) => {
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body), ...fields });
    stream.end(body);
  })) return;
  if (path === '/tunnel-upload' || path === '/tunnel-upload-unknown') {
    const socket = stream.session.socket;
    const protocol = stream.session.alpnProtocol;
    const tunnel = tunnelPorts.get(socket.remotePort);
    collectTunnelUpload(protocol, path.endsWith('-unknown'), stream, headers, headers[':method'], tunnel,
      socket.servername, (status, body) => {
        stream.respond({
          ':status': status,
          'content-length': String(Buffer.byteLength(body)),
          'x-fixture-tunnel': status === 201 ? 'yes' : 'no',
          'x-origin-alpn': protocol,
        });
        stream.end(body);
      });
    return;
  }
  if (exchangeReportH2(path, headers[':method'], headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(stream.session.socket.remotePort),
  }, (status, body) => {
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body) });
    stream.end(body);
  }, (fields, first, second) => {
    stream.respond({ ':status': 200, ...fields }, { waitForTrailers: true });
    stream.on('wantTrailers', () => stream.sendTrailers({ 'x-report-complete': 'yes' }));
    stream.write(first);
    return () => stream.end(second);
  })) return;
  if (clientReport(path, headers[':method'], headers, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername, proxied: true,
    tunnel: tunnelPorts.get(stream.session.socket.remotePort),
  }, (status, body) => {
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body) });
    stream.end(body);
  }, (fields, first, second) => {
    stream.respond({ ':status': 200, ...fields }, { waitForTrailers: true });
    stream.on('wantTrailers', () => stream.sendTrailers({ 'x-report-complete': 'yes' }));
    stream.write(first);
    return () => stream.end(second);
  })) return;
  if (requestId(path, headers[':method'], headers, stream, {
    protocol: stream.session.alpnProtocol, sni: stream.session.socket.servername,
    tunnel: tunnelPorts.get(stream.session.socket.remotePort), session: stream.session,
    streamId: stream.id, proxied: true,
    otherOrigin: `https://localhost:${httpsServer.address().port}`,
  }, (status, body, fields) => {
    const head = headers[':method'] === 'HEAD';
    stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body), ...fields },
      { endStream: head });
    if (!head) stream.end(body);
  })) return;
  if (path === '/tunnel-catalog') {
    const socket = stream.session.socket;
    const tunnel = tunnelPorts.get(socket.remotePort);
    catalogTunnel(stream.session.alpnProtocol, stream, headers, headers[':method'], tunnel,
      socket.servername, headers[':authority'], (status, body, fields) => {
        stream.respond({
          ':status': status,
          ...(status === 204 ? {} : { 'content-length': Buffer.byteLength(body) }),
          ...fields,
        }, { endStream: status === 204 });
        if (status !== 204) stream.end(body);
      });
    return;
  }
  if (path === '/tunnel-flow-report') {
    const socket = stream.session.socket;
    const tunnel = tunnelPorts.get(socket.remotePort);
    const expected = Buffer.from('{"report":"' + 'r'.repeat(8179) + '"}');
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      const count = ++connectFlowReports;
      const window = stream.session.localSettings.initialWindowSize;
      const valid = count === 1 && tunnel !== undefined && window === 4096 &&
        socket.servername === 'localhost' && stream.session.alpnProtocol === 'h2' &&
        headers[':method'] === 'POST' &&
        headers[':authority'] === `localhost:${h2Server.address().port}` &&
        headers['content-length'] === String(expected.length) &&
        headers['content-type'] === 'application/json' && headers.accept === 'text/plain' &&
        headers['proxy-authorization'] === undefined && headers.authorization === undefined &&
        Buffer.concat(parts).equals(expected);
      stream.respond({
        ':status': valid ? 201 : 400,
        'x-fixture-report-count': String(count),
        'x-fixture-tunnel': String(tunnel),
        'x-fixture-initial-window': String(window),
        'x-fixture-accepted-tunnels': String(acceptedTunnels),
      });
      stream.end(valid ? 'accepted exact CONNECT 8192-byte report' : 'unexpected tunneled report');
    });
    return;
  }
  if (path === '/tunnel-put') {
    const tunnel = tunnelPorts.get(stream.session.socket.remotePort);
    const parts = [];
    stream.on('data', part => parts.push(part));
    stream.on('end', () => {
      const receipt = putReceipt('h2', tunnel, headers[':method'], headers, Buffer.concat(parts));
      const text = receipt ?? 'unexpected request';
      stream.respond({
        ':status': receipt === null ? 400 : 200,
        'content-length': String(Buffer.byteLength(text)), 'x-fixture-tunnel': String(tunnel),
      });
      stream.end(text);
    });
    return;
  }
  if (path === '/tunnel-save' || path === '/tunnel-saved') {
    const tunnel = tunnelPorts.get(stream.session.socket.remotePort);
    const session = stream.session;
    const parts = [];
    stream.on('data', chunk => parts.push(chunk));
    stream.on('end', () => {
      const body = Buffer.concat(parts);
      const valid = tunnel !== undefined && stream.id === 1 &&
        session.alpnProtocol === 'h2' && headers.accept === 'text/plain' &&
        headers['proxy-authorization'] === undefined;
      if (path === '/tunnel-save' && valid && headers[':method'] === 'POST' &&
          headers['content-type'] === 'application/json' &&
          body.equals(Buffer.from('{"title":"Oak"}'))) {
        bufferedSave = { tunnel, session };
        stream.respond({ ':status': 303, location: '/tunnel-saved' }, { endStream: true });
        return;
      }
      // Other tests can use the peer concurrently; require a new tunnel, not a globally consecutive ID.
      const receipt = path === '/tunnel-saved' && valid && bufferedSave &&
        tunnel > bufferedSave.tunnel && session !== bufferedSave.session &&
        headers[':method'] === 'GET' && headers['content-type'] === undefined &&
        body.length === 0;
      bufferedSave = undefined;
      const text = receipt ? 'receipt: one POST, one GET, two tunnels' : 'unexpected receipt exchange';
      stream.respond({
        ':status': receipt ? 200 : 400,
        'content-type': 'text/plain',
        'content-length': String(Buffer.byteLength(text)),
        'x-origin-alpn': session.alpnProtocol,
        'x-fixture-connects': receipt ? '2' : '0',
      });
      stream.end(text);
    });
    return;
  }
  if (path === '/redirect-start' || path === '/redirect-receipt') {
    const tunnel = tunnelPorts.get(stream.session.socket.remotePort);
    const normal = tunnel !== undefined && headers[':method'] === 'GET' &&
      !headers['proxy-authorization'] && stream.id === 1;
    if (path === '/redirect-start' && normal) {
      redirectStart = { tunnel, session: stream.session };
      stream.respond({ ':status': 302, location: '/redirect-receipt' }, { endStream: true });
      return;
    }
    const receipt = path === '/redirect-receipt' && normal && redirectStart &&
      tunnel > redirectStart.tunnel && stream.session !== redirectStart.session;
    redirectStart = undefined;
    const body = receipt ? 'receipt on fresh tunnel' : 'unexpected redirect exchange';
    stream.respond({
      ':status': receipt ? 200 : 400,
      'content-length': String(Buffer.byteLength(body)),
      'x-origin-alpn': stream.session.alpnProtocol,
      'x-origin-proxy-auth': headers['proxy-authorization'] ? 'seen' : 'absent',
      'x-fixture-connects': receipt ? '2' : '0',
    });
    stream.end(body);
    return;
  }
  const tag = '"tunnel-v1"';
  const matched = headers['if-none-match'] === tag;
  const body = 'h2 secure';
  stream.respond({
    ':status': matched ? 304 : 200,
    'content-length': String(Buffer.byteLength(body)),
    'x-origin-alpn': stream.session.alpnProtocol,
    'x-origin-proxy-auth': headers['proxy-authorization'] ? 'seen' : 'absent',
    'x-fixture-tunnel': tunnelPorts.has(stream.session.socket.remotePort) ? 'yes' : 'no',
    'x-origin-session': String(stream.session.__originFixtureSession),
    'x-origin-stream': String(stream.id),
    'x-fixture-origin-host': headers[':authority'] || 'none',
    'x-fixture-origin-sni': stream.session.socket.servername || 'none',
    etag: tag,
  }, { endStream: matched });
  if (!matched) stream.end(body);
});

function parseHead(buf) {
  const idx = buf.indexOf('\r\n\r\n');
  if (idx < 0) return null;
  const lines = buf.slice(0, idx).toString('latin1').split('\r\n');
  const [method, target, version] = lines[0].split(' ');
  const headers = {};
  for (const line of lines.slice(1)) {
    const i = line.indexOf(':');
    if (i > 0) headers[line.slice(0, i).toLowerCase()] = line.slice(i + 1).trim();
  }
  return { method, target, version, headers, rest: buf.slice(idx + 4) };
}
const proxy = net.createServer((client) => {
  let buf = Buffer.alloc(0);
  const onData = (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    const req = parseHead(buf);
    if (!req) return;
    client.removeListener('data', onData);
    if (req.headers['proxy-authorization'] !== expected) {
      client.end('HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm="test"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
      return;
    }
    if (receiptPath) {
      fs.appendFileSync(receiptPath, JSON.stringify({ method: req.method, target: req.target, remote: client.remoteAddress }) + '\n');
    }
    if (req.method === 'CONNECT') {
      if (req.headers.authorization !== undefined || req.headers.traceparent !== undefined) {
        client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
        return;
      }
      const idx = req.target.lastIndexOf(':');
      const host = req.target.slice(0, idx);
      const port = Number(req.target.slice(idx + 1));
      const h2 = port === h2Server.address().port;
      if (host !== 'localhost' || (!h2 && port !== httpsServer.address().port)) {
        client.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
        return;
      }
      const upstream = net.connect(port, '127.0.0.1', () => {
        const upstreamPort = upstream.localPort;
        tunnelPorts.set(upstreamPort, ++acceptedTunnels);
        upstream.once('close', () => tunnelPorts.delete(upstreamPort));
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        if (req.rest.length) upstream.write(req.rest);
        upstream.pipe(client);
        client.pipe(upstream);
      });
      upstream.on('error', () => client.destroy());
      client.on('error', () => upstream.destroy());
      return;
    }
    const uploadAuthority = `127.0.0.1:${httpServer.address().port}`;
    const uploadTarget = ['/forward-upload?batch=7', '/forward-upload-unknown?batch=7', '/scoped-forward/catalog/upload?batch=7']
      .find(path => req.target === `http://${uploadAuthority}${path}`);
    const bufferedPath = ['/buffered-forward/drafts?mode=receipt', '/accept-forward/drafts?mode=receipt']
      .find(path => req.target === `http://${uploadAuthority}${path}`);
    const buffered = req.method === 'POST' && bufferedPath !== undefined;
    const reportPath = ['/client-report/download?mode=fixed', '/client-report/download?mode=chunked']
      .find(path => req.target === `http://${uploadAuthority}${path}`);
    const forwardExchangePath = '/exchange-report-forward?batch=7';
    const forwardExchange = req.method === 'POST' &&
      req.target === `http://${uploadAuthority}${forwardExchangePath}` &&
      req.headers['content-length'] === '12' &&
      req.headers['content-type'] === 'text/plain';
    if ((forwardExchange || buffered || (req.method === 'PUT' && uploadTarget) || (req.method === 'GET' && reportPath)) &&
        req.version === 'HTTP/1.1' && req.headers.host === uploadAuthority) {
      if (buffered) {
        if (bufferedPath.startsWith('/accept-forward/')) acceptPostPeer = client;
        else bufferedForwardProxyPeer = client;
      }
      const path = forwardExchange ? forwardExchangePath :
        buffered ? bufferedPath : (reportPath ?? uploadTarget);
      client.pause();
      const upstream = net.connect(httpServer.address().port, '127.0.0.1', () => {
        const port = upstream.localPort;
        forwardedUploadPorts.add(port);
        upstream.once('close', () => forwardedUploadPorts.delete(port));
        const forwarded = Object.entries(req.headers)
          .filter(([key]) => key !== 'proxy-authorization' && key !== 'proxy-connection')
          .map(([key, value]) => `${key}: ${value}`);
        upstream.write([`${req.method} ${path} HTTP/1.1`, ...forwarded, '', ''].join('\r\n'));
        if (req.rest.length) upstream.write(req.rest);
        upstream.pipe(client);
        client.pipe(upstream);
      });
      upstream.on('error', () => client.destroy());
      client.on('close', () => upstream.destroy());
      return;
    }
    if (req.method === 'GET' || req.method === 'HEAD') {
      let u;
      try { u = new URL(req.target); } catch (_) { client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n'); return; }
      if (u.origin !== `http://127.0.0.1:${httpServer.address().port}`) {
        client.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
        return;
      }
      if (u.pathname.startsWith('/scoped-forward/') &&
          (req.target !== `http://${uploadAuthority}${u.pathname}${u.search}` ||
           req.headers.host !== uploadAuthority)) {
        client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
        return;
      }
      const bufferedReceipt = u.pathname === '/buffered-forward/receipt';
      const acceptReceipt = u.pathname === '/accept-forward/receipt';
      if (acceptReceipt && (req.target !== `http://${uploadAuthority}/accept-forward/receipt` ||
          req.headers.host !== uploadAuthority || !acceptPostPeer || acceptPostPeer === client ||
          (req.method === 'HEAD' && (!acceptGetPeer || acceptGetPeer === client)))) {
        client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
        return;
      }
      if (acceptReceipt && req.method === 'GET') acceptGetPeer = client;
      if (u.pathname.startsWith('/buffered-forward/') &&
          (req.target !== `http://${uploadAuthority}${u.pathname}${u.search}` ||
           req.headers.host !== uploadAuthority ||
           (bufferedReceipt && (!bufferedForwardProxyPeer || bufferedForwardProxyPeer === client)))) {
        client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
        return;
      }
      const outHeaders = {};
      for (const [k, v] of Object.entries(req.headers)) {
        if (k === 'proxy-authorization' || k === 'proxy-connection') continue;
        outHeaders[k] = v;
      }
      const upstreamReq = http.request({ host: u.hostname, port: u.port || 80, method: req.method, path: u.pathname + u.search, headers: outHeaders }, (up) => {
        const chunks = [];
        up.on('data', c => chunks.push(c));
        up.on('end', () => {
          const body = Buffer.concat(chunks);
          const lines = [`HTTP/1.1 ${up.statusCode} ${up.statusMessage || 'OK'}`];
          for (const [k, v] of Object.entries(up.headers)) {
            if (k.toLowerCase() === 'connection' || k.toLowerCase() === 'transfer-encoding') continue;
            if (Array.isArray(v)) for (const x of v) lines.push(`${k}: ${x}`); else lines.push(`${k}: ${v}`);
          }
          lines.push('X-Proxy-Auth-Seen: yes');
          if (bufferedReceipt || acceptReceipt) lines.push('X-Fixture-Proxy-Receipt: fresh');
          lines.push('Connection: close');
          const head = lines.join('\r\n') + '\r\n\r\n';
          client.end(req.method === 'HEAD' ? head : Buffer.concat([Buffer.from(head), body]));
        });
      });
      upstreamReq.on('error', () => client.end('HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n'));
      upstreamReq.end();
      return;
    }
    client.end('HTTP/1.1 405 Method Not Allowed\r\nConnection: close\r\n\r\n');
  };
  client.on('data', onData);
  client.on('error', () => {});
});
httpServer.listen(0, '127.0.0.1', () => {
  httpsServer.listen(0, '127.0.0.1', () => {
    h2Server.listen(0, '127.0.0.1', () => {
      proxy.listen({ port: Number(proxyPort), host: proxyHost, ipv6Only: proxyHost === '::1' }, () => {
        fs.writeFileSync(configPath, JSON.stringify({
          httpOrigin: `http://127.0.0.1:${httpServer.address().port}`,
          httpsOrigin: `https://localhost:${httpsServer.address().port}`,
          h2Origin: `https://localhost:${h2Server.address().port}`,
          proxy: `http://${proxyHost === '::1' ? '[::1]' : proxyHost}:${proxy.address().port}`,
        }), 'utf8');
      });
    });
  });
});

process.on('SIGTERM', () => { httpServer.close(); httpsServer.close(); h2Server.close(); proxy.close(); process.exit(0); });
