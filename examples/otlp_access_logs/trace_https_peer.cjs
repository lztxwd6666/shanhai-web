// Fixed owned HTTP/2-only origin for the positive trace correlation proof.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http2 = require('node:http2');
const [cert, key, ready, wire] = process.argv.slice(2);
const server = http2.createSecureServer({
  cert: fs.readFileSync(cert), key: fs.readFileSync(key), allowHTTP1: false,
});
const paths = [];
const headers = [];
server.on('stream', (stream, fields, _flags, raw) => {
  assert.equal(fields[':method'], 'GET');
  const path = fields[':path'];
  assert.equal(path, paths.length === 0 ? '/report-source' : '/report-receipt');
  paths.push(path);
  headers.push(raw.flatMap((name, i) => i % 2 === 0 && name === 'traceparent' ? [raw[i + 1]] : []));
  const alpn = stream.session.socket.alpnProtocol;
  assert.equal(alpn, 'h2');
  if (paths.length === 1) {
    stream.respond({ ':status': 302, location: '/report-receipt', 'content-length': 0 });
    stream.end();
  } else {
    fs.writeFileSync(wire, JSON.stringify({ alpn, paths, headers }));
    stream.respond({ ':status': 200, 'content-length': 12 });
    stream.end('report ready');
  }
});
server.listen(0, '127.0.0.1', () => fs.writeFileSync(ready, String(server.address().port)));
