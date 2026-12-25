import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createSecureServer } from "node:http2";
import { createServer } from "node:https";
import { join } from "node:path";
import { promisify } from "node:util";

const [binary, directory] = process.argv.slice(2);
const run = promisify(execFile);
const tls = {
  key: readFileSync(join(directory, "server.key")),
  cert: readFileSync(join(directory, "server.pem")),
};
const id = "書架-🍵-é";
const expectedIds = [undefined, id, id, undefined];
const bodies = [
  `id: ${id}\ndata: catalog first\n\nid: unfinished\n`,
  "data: catalog delta\n\n",
  "id:\n\n",
  "data: fresh catalog\n\n",
];
const outputs = [
  `catalog first\ncursor: ${id}\n`,
  "catalog delta\n",
  "cursor: \n",
  "fresh catalog\n",
];

async function verify(protocol) {
  const seen = [];
  const sessions = new Set();
  let failure, connections = 0;
  const handle = (request, response) => {
    try {
      const index = seen.length;
      assert.ok(index < bodies.length, "unexpected additional SSE request");
      assert.equal(request.httpVersionMajor, protocol);
      assert.equal(request.socket.servername, "localhost");
      assert.equal(request.method, "GET");
      assert.equal(request.url, "/finite");
      assert.equal(request.headers[protocol === 2 ? ":authority" : "host"], `localhost:${peer.address().port}`);
      assert.equal(request.headers.connection, protocol === 2 ? undefined : "close");
      assert.equal(request.headers.accept, "text/event-stream");
      assert.equal(request.headers["accept-encoding"], "identity");
      assert.equal(request.headers.authorization, undefined);
      assert.equal(request.headers.cookie, undefined);
      const values = [];
      for (let i = 0; i < request.rawHeaders.length; i += 2) {
        if (request.rawHeaders[i].toLowerCase() === "last-event-id") {
          // Node exposes header octets as Latin-1 strings. Compare the
          // original UTF-8 bytes, not the displayed cursor spelling.
          values.push(Buffer.from(request.rawHeaders[i + 1], "latin1"));
        }
      }
      const expected = expectedIds[index];
      assert.deepEqual(values, expected === undefined ? [] : [Buffer.from(expected, "utf8")]);
      seen.push(index);
      const body = Buffer.from(bodies[index], "utf8");
      response.writeHead(200, {
        "Content-Type": "text/event-stream",
        "Content-Length": body.length,
      });
      response.end(body);
    } catch (error) {
      failure = error;
      response.destroy();
    }
  };
  const peer = protocol === 2
    ? createSecureServer({ ...tls, allowHTTP1: false }, handle)
    : createServer({ ...tls, ALPNProtocols: ["http/1.1"] }, handle);
  peer.on("secureConnection", () => { connections += 1; });
  peer.on("session", (session) => {
    sessions.add(session);
    session.on("close", () => sessions.delete(session));
  });
  peer.listen(0, "127.0.0.1");
  await once(peer, "listening");
  try {
    const args = ["--tls-ca", join(directory, "ca.pem"), String(peer.address().port)];
    let cursor;
    for (let i = 0; i < bodies.length; i += 1) {
      // These are four explicit user calls. No update preserves the old
      // cursor; a present but empty update clears it.
      const call = cursor === undefined ? args : [...args, cursor];
      const { stdout, stderr } = await run(binary, call, {
        env: { PATH: process.env.PATH },
        timeout: 5000,
      });
      assert.equal(stderr, "");
      assert.equal(stdout, outputs[i]);
      const update = stdout.split("\n").find(line => line.startsWith("cursor: "));
      if (update !== undefined) cursor = update.slice("cursor: ".length) || undefined;
      assert.equal(seen.length, i + 1, "one explicit call must send one request");
      assert.equal(connections, i + 1, "one explicit call must use one fresh verified connection");
    }
    assert.equal(cursor, undefined);
    assert.deepEqual(seen, [0, 1, 2, 3]);
    console.log(`verified HTTPS/${protocol} manual SSE: exact UTF-8 cursor, no-update retention, silent reset, four explicit connections`);
  } catch (error) {
    throw failure ?? error;
  } finally {
    for (const session of sessions) session.destroy();
    if (protocol === 1) peer.closeAllConnections();
    await new Promise(resolve => peer.close(resolve));
  }
}

for (const protocol of [1, 2]) await verify(protocol);
