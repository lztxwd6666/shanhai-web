const fs = require('node:fs');
const https = require('node:https');

const [keyPath, certPath, configPath] = process.argv.slice(2);
let handshakes = 0;
let requests = 0;
const server = https.createServer({
  key: fs.readFileSync(keyPath),
  cert: fs.readFileSync(certPath),
  ALPNProtocols: ['http/1.1'],
}, (req, res) => {
  requests++;
  if (req.url === '/chunked-catalog') {
    res.writeHead(200, {
      'Content-Type': 'text/plain',
      'Transfer-Encoding': 'chunked',
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol,
    });
    res.write('bo');
    res.end('oks');
    return;
  }
  if (req.url === '/range-catalog') {
    const partial = req.headers.range === 'bytes=2-4';
    const body = partial ? '234' : '0123456789';
    res.writeHead(partial ? 206 : 200, {
      'Content-Length': body.length,
      ...(partial ? { 'Content-Range': 'bytes 2-4/10' } : {}),
      'X-Loopback-Connection': String(req.socket.remotePort),
      'X-Loopback-ALPN': req.socket.alpnProtocol,
    });
    res.end(body);
    return;
  }
  const tag = '"books-v1"';
  const matched = req.headers['if-none-match'] === tag;
  res.writeHead(matched ? 304 : 200, {
    'Content-Length': 5,
    ETag: tag,
    'X-Loopback-Connection': String(req.socket.remotePort),
    'X-Loopback-Handshakes': String(handshakes),
    'X-Loopback-Requests': String(requests),
    'X-Loopback-ALPN': req.socket.alpnProtocol,
  });
  res.end(matched ? undefined : 'books');
});
server.on('secureConnection', () => handshakes++);
server.listen(0, '127.0.0.1', () => {
  fs.writeFileSync(configPath, JSON.stringify({origin: `https://localhost:${server.address().port}`}));
});
