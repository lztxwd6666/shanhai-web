// An explicit local-only integration command, not a runtime dependency.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { createServer } from "node:http2";
import { fileURLToPath } from "node:url";

const cwd = fileURLToPath(new URL("../../", import.meta.url));
const post = process.argv[2] === "--post";
assert.ok(process.argv.length === (post ? 3 : 2), "usage: node run.mjs [--post]");
const catalog = Buffer.from('{"title":"Catalog"}');
const peer = createServer(post ? { settings: { initialWindowSize: catalog.length } } : {});
const sessions = new Set();
let sessionCount = 0;
let requestCount = 0;
let trailerCount = 0;

peer.on("session", (session) => {
  sessionCount++;
  sessions.add(session);
  session.once("close", () => sessions.delete(session));
});
peer.on("stream", (stream, fields) => {
  requestCount++;
  assert.equal(fields[":method"], post ? "POST" : "GET");
  assert.equal(fields[":scheme"], "http");
  assert.equal(fields[":authority"], "catalog.example");
  if (post) {
    assert.equal(fields[":path"], "/books");
    assert.equal(fields["content-type"], "application/json");
    assert.equal(fields["content-length"], String(catalog.length));
    const parts = [];
    stream.on("data", (part) => parts.push(part));
    stream.once("end", () => {
      assert.deepEqual(Buffer.concat(parts), catalog);
      stream.respond({ ":status": 201, "content-length": "7" });
      stream.end("created");
    });
    return;
  }
  assert.equal(fields[":path"], "/assets/catalog.txt?sort=title");
  stream.respond(
    { ":status": 200, "content-length": "70000", trailer: "server-timing" },
    { waitForTrailers: true },
  );
  stream.once("wantTrailers", () => {
    trailerCount++;
    stream.sendTrailers({ "server-timing": "catalog;dur=12" });
  });
  stream.end(Buffer.alloc(70000, "x"));
});

peer.listen(0, "127.0.0.1");
await once(peer, "listening");
let child;
try {
  child = spawn("moon", [
    "test", post ? "server/http2_node_interop/post_test.mbt" : "server/http2_node_interop/client_test.mbt",
    "--target", "native", "--deny-warn", "-j", "2",
  ], {
    cwd,
    env: { ...process.env, SHANHAI_NODE_H2_INTEROP_PORT: String(peer.address().port) },
    stdio: "inherit",
    timeout: 60000,
    killSignal: "SIGKILL",
  });
  const [code, signal] = await once(child, "exit");
  assert.equal(signal, null);
  assert.equal(code, 0);
  assert.equal(sessionCount, 1);
  assert.equal(requestCount, 1);
  assert.equal(trailerCount, post ? 0 : 1);
  for (const session of sessions) {
    await once(session, "close", { signal: AbortSignal.timeout(1000) });
  }
  assert.equal(sessions.size, 0, "the owned client must close its session");
  console.log(`One loopback ${post ? "POST" : "GET"} passed with Node ${process.versions.node}, nghttp2 ${process.versions.nghttp2}.`);
} finally {
  if (child?.exitCode === null && child.signalCode === null) child.kill("SIGKILL");
  for (const session of sessions) session.destroy();
  peer.close();
}
