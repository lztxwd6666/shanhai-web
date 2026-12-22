// Paced ordinary GETs on one owned, verified IPv4 loopback session.
const assert = require('node:assert/strict');
const { once } = require('node:events');
const { readFileSync } = require('node:fs');
const http2 = require('node:http2');
const { setTimeout: delay } = require('node:timers/promises');

const now = () => Number(process.hrtime.bigint()) / 1e6;
const SPACING_MS = 50;
const SAMPLES = 15;
const expected = Buffer.from('hello over TLS');

async function readComplete(stream) {
  let size = 0;
  const chunks = [];
  for await (const chunk of stream) {
    size += chunk.length;
    assert.ok(size <= expected.length);
    chunks.push(chunk);
  }
  return { done: now(), body: Buffer.concat(chunks) };
}

async function sample(session, id) {
  const start = now();
  const stream = session.request({ ':authority': 'localhost', ':path': '/' });
  let headersAt;
  let status;
  stream.once('response', headers => {
    headersAt = now();
    status = headers[':status'];
  });
  const { done, body } = await readComplete(stream);
  assert.equal(status, 200);
  assert.equal(stream.id, id);
  assert.deepEqual(body, expected);
  assert.ok(start <= headersAt && headersAt <= done);
  return { start, headers: headersAt - start, body: done - start };
}

function summarize(samples) {
  const sorted = [...samples].sort((a, b) => a - b);
  return { median_ms: +sorted[sorted.length >> 1].toFixed(3), max_ms: +sorted.at(-1).toFixed(3) };
}

async function main(port) {
  assert.ok(Number.isInteger(port) && port > 0 && port <= 65535);
  const session = http2.connect(`https://127.0.0.1:${port}`, {
    ca: readFileSync('server/tls/test_fixtures/cert.pem'),
    servername: 'localhost',
    rejectUnauthorized: true,
  });
  try {
    await once(session, 'connect');
    assert.equal(session.alpnProtocol, 'h2');
    const socket = session.socket;
    assert.equal(socket.authorized, true);
    const tls = socket.getProtocol();
    const cipher = socket.getCipher().standardName;
    let previous = await sample(session, 1); // warmup; handshake is not timed
    const headers = [];
    const body = [];
    for (let i = 0; i < SAMPLES; i++) {
      let remaining;
      while ((remaining = previous.start + SPACING_MS - now()) > 0) {
        await delay(Math.ceil(remaining));
      }
      const entry = await sample(session, 3 + 2 * i);
      assert.ok(entry.start - previous.start >= SPACING_MS);
      assert.equal(session.socket, socket);
      headers.push(entry.headers);
      body.push(entry.body);
      previous = entry;
    }
    console.log(JSON.stringify({
      alpn: 'h2', tls, cipher, node: process.version, node_openssl: process.versions.openssl,
      sessions: 1, warmup: 1, samples: SAMPLES, start_spacing_ms: SPACING_MS,
      response_headers: summarize(headers), response_complete: summarize(body),
    }));
  } finally {
    session.destroy();
  }
}

if (require.main === module) {
  main(Number(process.argv[2])).catch(error => { console.error(error); process.exitCode = 1; });
}
module.exports = { sample, readComplete, now, expected, SPACING_MS };
