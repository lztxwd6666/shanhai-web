// Independent Node client for a positive, owned loopback mTLS reload check.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http2 = require('node:http2');
const { once } = require('node:events');
const { createInterface } = require('node:readline');
const { X509Certificate } = require('node:crypto');

const [port, mode = 'default'] = process.argv.slice(2);
assert.ok(mode === 'default' || mode === 'sni');
const name = mode === 'sni' ? 'alt.fixture.test' : 'fixture.test';
const authority = `https://127.0.0.1:${port}`;
const defaultPath = 'server/tls/test_fixtures/cert.pem';
const certPath = mode === 'sni' ? 'server/tls/test_fixtures/alt_cert.pem' : defaultPath;
const options = {
  ca: fs.readFileSync('trusted.pem'),
  cert: fs.readFileSync('member.pem'), key: fs.readFileSync('member.key'),
  rejectUnauthorized: true,
};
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

async function main() {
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
