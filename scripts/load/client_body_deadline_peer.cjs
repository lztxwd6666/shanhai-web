// Independent stdlib peer for one warmed, serial catalog exchange per protocol.
// A finite response starts normally, then schedules a delayed final chunk.
const fs = require('node:fs');
const https = require('node:https');
const http2 = require('node:http2');
const [keyPath, certPath, readyPath, receiptPath] = process.argv.slice(2);
const tls = { key: fs.readFileSync(keyPath), cert: fs.readFileSync(certPath) };
const completed = {};
const identities = new WeakMap();
let nextIdentity = 1;
function identity(connection) {
  if (!identities.has(connection)) identities.set(connection, nextIdentity++);
  return identities.get(connection);
}
function receipt(protocol, state) {
  completed[protocol] = state;
  if (Object.keys(completed).length === 2) {
    fs.writeFileSync(receiptPath, JSON.stringify(completed));
  }
}

// Both listeners handle the same three small GETs. No state crosses protocols.
function catalog(protocol) {
  const state = { requests: [], prefixBytes: 0, closed: null };
  let reportClose;
  const closed = new Promise(resolve => { reportClose = resolve; });
  return async function handle(method, path, conn, stream, respond, begin, onClose) {
    const connection = identity(conn);
    state.requests.push({ method, path, connection, stream });
    if (method !== 'GET') {
      respond(405, 'GET only');
      return;
    }
    if (path === '/catalog/warm' && state.requests.length === 1) {
      respond(200, 'ready', { 'x-connection-id': String(connection) });
      return;
    }
    if (path === '/catalog/body' && state.requests.length === 2) {
      onClose(code => {
        state.closed = code;
        reportClose();
      });
      // Correct Content-Length: the ordinary report would finish after 700 ms.
      // The client deadline is shorter, so the peer may observe cancellation.
      begin('bo', err => { if (!err) state.prefixBytes = 2; });
      return;
    }
    if (path === '/catalog/receipt' && state.requests.length === 3) {
      let timer;
      await Promise.race([
        closed,
        new Promise(resolve => { timer = setTimeout(resolve, 2000); }),
      ]);
      clearTimeout(timer);
      const [warm, delayed] = state.requests;
      const valid = state.prefixBytes === 2 &&
        warm.connection === delayed.connection &&
        (protocol === 'h2'
          ? state.closed === 'cancel' && connection === warm.connection &&
              warm.stream === 1 && delayed.stream === 3 && stream === 5
          : state.closed === 'socket-close' && connection !== warm.connection);
      if (valid) receipt(protocol, state);
      respond(valid ? 200 : 409, valid ? 'deadline receipt' : 'missing deadline receipt', {
        'x-connection-id': String(connection),
        'x-timeout-result': state.closed || 'not closed',
      });
      return;
    }
    respond(409, 'unexpected catalog request');
  };
}
const h1Catalog = catalog('http/1.1');
const h1 = https.createServer({ ...tls, ALPNProtocols: ['http/1.1'] }, (req, res) => {
  void h1Catalog(req.method, req.url, req.socket, null,
    (status, body, fields = {}) =>
      res.writeHead(status, { 'content-length': Buffer.byteLength(body), ...fields }).end(body),
    (prefix, cb) => {
      res.writeHead(200, { 'content-length': '5', 'content-type': 'text/plain' });
      res.write(prefix, cb);
      const timer = setTimeout(() => res.end('oks'), 700);
      res.once('close', () => clearTimeout(timer));
    },
    record => req.socket.once('close', () => record('socket-close')),
  ).catch(() => res.destroy());
});
const h2Catalog = catalog('h2');
const h2 = http2.createSecureServer(tls);
h2.on('session', session => session.on('error', () => {}));
h2.on('stream', (stream, headers) => {
  stream.on('error', () => {});
  void h2Catalog(headers[':method'], headers[':path'], stream.session, stream.id,
    (status, body, fields = {}) => {
      stream.respond({ ':status': status, 'content-length': Buffer.byteLength(body), ...fields });
      stream.end(body);
    },
    (prefix, cb) => {
      stream.respond({ ':status': 200, 'content-length': '5', 'content-type': 'text/plain' });
      stream.write(prefix, cb);
      const timer = setTimeout(() => stream.end('oks'), 700);
      stream.once('close', () => clearTimeout(timer));
    },
    record => stream.once('close', () =>
      record(stream.rstCode === http2.constants.NGHTTP2_CANCEL ? 'cancel' : 'other-close')),
  ).catch(() => stream.destroy());
});
h1.listen(0, '127.0.0.1', () => {
  h2.listen(0, '127.0.0.1', () => {
    fs.writeFileSync(readyPath, JSON.stringify({
      h1: h1.address().port,
      h2: h2.address().port,
    }));
  });
});
