// Independent Node client for a positive, owned loopback mTLS reload check.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http2 = require('node:http2');
const { once } = require('node:events');
const { X509Certificate } = require('node:crypto');

const [port] = process.argv.slice(2);
const authority = `https://127.0.0.1:${port}`;
const certPath = 'server/tls/test_fixtures/cert.pem';
const options = {
  servername: 'fixture.test', ca: fs.readFileSync('trusted.pem'),
  cert: fs.readFileSync('member.pem'), key: fs.readFileSync('member.key'),
  rejectUnauthorized: true,
};
const configured = () => new X509Certificate(fs.readFileSync(certPath)).raw;

async function open() {
  const session = http2.connect(authority, options);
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

async function check(session, expectedStream) {
  const stream = session.request({ ':authority': 'fixture.test', ':path': '/' });
  let status;
  stream.once('response', headers => { status = headers[':status']; });
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  assert.equal(stream.id, expectedStream);
  assert.equal(status, 200);
  assert.equal(Buffer.concat(chunks).toString('utf8'), 'hello over TLS');
}

async function main() {
  const old = await open();
  try {
    const socket = old.socket;
    const leaf = configured();
    assert.deepEqual(socket.getPeerCertificate().raw, leaf);
    await check(old, 1);
    fs.writeFileSync('first-h2-ready', 'ready\n');
    const [command] = await once(process.stdin, 'data');
    process.stdin.pause();
    assert.equal(command.toString(), 'reload\n');
    const next = configured();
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
  console.log('mTLS HTTP/2: one session survived rotation and a fresh session verified the replacement');
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
