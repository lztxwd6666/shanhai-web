const http = require('http');
const https = require('https');
const net = require('net');
const fs = require('fs');
const [keyPath, certPath, configPath, user, pass] = process.argv.slice(2);
const expected = 'Basic ' + Buffer.from(`${user}:${pass}`).toString('base64');
const originBody = (name, req) => `${name}|seen=${req.headers['proxy-authorization'] ? 'yes' : 'no'}`;
const httpServer = http.createServer((req, res) => {
  res.writeHead(200, { 'content-type': 'text/plain', 'content-length': Buffer.byteLength(originBody('forward-ok', req)) });
  res.end(originBody('forward-ok', req));
});
const httpsServer = https.createServer({
  key: fs.readFileSync(keyPath), cert: fs.readFileSync(certPath),
}, (req, res) => {
  const body = originBody('secure-ok', req);
  res.writeHead(200, { 'content-type': 'text/plain', 'content-length': Buffer.byteLength(body) });
  res.end(body);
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
    if (req.method === 'CONNECT') {
      const idx = req.target.lastIndexOf(':');
      const host = req.target.slice(0, idx);
      const port = Number(req.target.slice(idx + 1));
      const upstream = net.connect(port, host === 'localhost' ? '127.0.0.1' : host, () => {
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        if (req.rest.length) upstream.write(req.rest);
        upstream.pipe(client);
        client.pipe(upstream);
      });
      upstream.on('error', () => client.destroy());
      client.on('error', () => upstream.destroy());
      return;
    }
    if (req.method === 'GET' || req.method === 'HEAD') {
      let u;
      try { u = new URL(req.target); } catch (_) { client.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n'); return; }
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
    proxy.listen(0, '127.0.0.1', () => {
      fs.writeFileSync(configPath, JSON.stringify({
        httpOrigin: `http://127.0.0.1:${httpServer.address().port}`,
        httpsOrigin: `https://localhost:${httpsServer.address().port}`,
        proxy: `http://127.0.0.1:${proxy.address().port}`,
      }), 'utf8');
    });
  });
});

process.on('SIGTERM', () => { httpServer.close(); httpsServer.close(); proxy.close(); process.exit(0); });
