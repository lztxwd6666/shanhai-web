// Keep one exact TLS/H2 session open across the owned paired rotation.
import assert from "node:assert/strict";
import { once } from "node:events";
import fs from "node:fs";
import http2 from "node:http2";
import tls from "node:tls";

const [portArg, caPath, beforePath, afterPath] = process.argv.slice(2);
const port = Number(portArg);
const ca = fs.readFileSync(caPath);
const before = fs.readFileSync(beforePath);
const after = fs.readFileSync(afterPath);

async function open(leaf) {
  const session = http2.connect(`https://localhost:${port}`, {
    createConnection: () => tls.connect({
      host: "127.0.0.1", port, servername: "localhost", ca,
      ALPNProtocols: ["h2"], rejectUnauthorized: true,
    }),
  });
  await once(session, "connect");
  assert.equal(session.alpnProtocol, "h2");
  assert.equal(session.socket.authorized, true);
  assert.deepEqual(session.socket.getPeerCertificate().raw, leaf);
  return session;
}

async function report(session, stream) {
  const req = session.request({ ":path": "/" });
  let head;
  req.on("response", (headers) => { head = headers; });
  let body = "";
  for await (const chunk of req) body += chunk;
  assert.equal(req.id, stream);
  assert.equal(head[":status"], 200);
  assert.equal(body, "hello from the same origin");
}

const old = await open(before);
let fresh;
try {
  await report(old, 1);
  const release = once(process.stdin, "data");
  console.log("retained HTTPS/2 certificate A ready");
  const [barrier] = await release;
  assert.equal(barrier.toString(), "published\n");
  process.stdin.pause();
  fresh = await open(after);
  await report(fresh, 1);
  assert.deepEqual(old.socket.getPeerCertificate().raw, before);
  await report(old, 3);
  console.log("fresh HTTPS/2 certificate B and retained A report verified");
  const oldClosed = once(old, "close");
  const freshClosed = once(fresh, "close");
  old.close();
  fresh.close();
  await Promise.all([oldClosed, freshClosed]);
} finally {
  old.destroy();
  fresh?.destroy();
}
