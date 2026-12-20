// Independent Node client for a positive, owned loopback mTLS lifecycle check.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http2 = require('node:http2');
const { once } = require('node:events');
const { createInterface } = require('node:readline');
const { X509Certificate } = require('node:crypto');

const [port, mode = 'default'] = process.argv.slice(2);
assert.ok(['default', 'sni', 'shutdown'].includes(mode));
const name = mode === 'sni' ? 'alt.fixture.test' : 'fixture.test';
const authority = `https://127.0.0.1:${port}`;
const defaultPath = 'server/tls/test_fixtures/cert.pem';
const certPath = mode === 'sni' ? 'server/tls/test_fixtures/alt_cert.pem' : defaultPath;
const options = {
  ca: fs.readFileSync('trusted.pem'),
  cert: fs.readFileSync('member.pem'), key: fs.readFileSync('member.key'),
  rejectUnauthorized: true,
};
if (mode === 'shutdown') {
  options.minVersion = 'TLSv1.3';
  options.maxVersion = 'TLSv1.3';
}
const configured = path => new X509Certificate(fs.readFileSync(path)).raw;

async function open(host = name) {
  const session = http2.connect(authority, { ...options, servername: host });
  try {
    await once(session, 'connect');
    assert.equal(session.alpnProtocol, 'h2');
    assert.equal(session.socket.authorized, true);
    return session;
  } catch (error) {
    session.destroy();
    throw error;
  }
}

async function check(session, expectedStream, host = name) {
  const stream = session.request({ ':authority': host, ':path': '/' });
  let status;
  stream.once('response', headers => { status = headers[':status']; });
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  assert.equal(stream.id, expectedStream);
  assert.equal(status, 200);
  assert.equal(Buffer.concat(chunks).toString('utf8'), 'hello over TLS');
}

async function checkShutdown() {
  const session = await open();
  try {
    assert.equal(session.socket.getProtocol(), 'TLSv1.3');
    assert.deepEqual(session.socket.getPeerCertificate().raw, configured(certPath));
    await check(session, 1);
    const closed = once(session, 'close');
    const goaway = once(session, 'goaway');
    fs.writeFileSync('first-h2-ready', 'ready\n');
    const result = await Promise.race([goaway, closed.then(() => null)]);
    assert.ok(result, 'HTTP/2 session closed without GOAWAY');
    const [code, lastStream] = result;
    assert.equal(code, http2.constants.NGHTTP2_NO_ERROR);
    assert.equal(lastStream, 1);
    await closed;
    fs.writeFileSync('h2-goaway-verified', 'verified\n');
    console.log('mTLS HTTP/2: idle TLS 1.3 session received GOAWAY(NO_ERROR) covering stream 1');
  } finally {
    session.destroy();
  }
}

async function main() {
  if (mode === 'shutdown') return checkShutdown();
  const originalDefault = configured(defaultPath);
  const old = await open();
  try {
    const socket = old.socket;
    const leaf = configured(certPath);
    assert.deepEqual(socket.getPeerCertificate().raw, leaf);
    await check(old, 1);
    const input = createInterface({ input: process.stdin });
    try {
      const command = once(input, 'line');
      fs.writeFileSync('first-h2-ready', 'ready\n');
      assert.deepEqual(await command, ['reload']);
    } finally {
      input.close();
    }
    const next = configured(certPath);
    assert.notDeepEqual(next, leaf);
    await check(old, 3);
    assert.equal(old.socket, socket);
    assert.deepEqual(socket.getPeerCertificate().raw, leaf);
    const fresh = await open();
    try {
      assert.deepEqual(fresh.socket.getPeerCertificate().raw, next);
      await check(fresh, 1);
    } finally {
      fresh.destroy();
    }
  } finally {
    old.destroy();
  }
  if (mode === 'sni') {
    assert.deepEqual(configured(defaultPath), originalDefault);
    const defaultSession = await open('fixture.test');
    try {
      assert.deepEqual(defaultSession.socket.getPeerCertificate().raw, originalDefault);
      await check(defaultSession, 1, 'fixture.test');
    } finally {
      defaultSession.destroy();
    }
  }
  console.log(`mTLS HTTP/2: retained and fresh sessions verified ${mode} rotation`);
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
