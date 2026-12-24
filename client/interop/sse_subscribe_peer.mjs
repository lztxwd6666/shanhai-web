import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createSecureServer } from "node:http2";
import { createServer } from "node:https";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import { promisify } from "node:util";

const [binary, directory] = process.argv.slice(2);
const run = promisify(execFile);
const tls = {
  key: readFileSync(join(directory, "server.key")),
  cert: readFileSync(join(directory, "server.pem")),
};

async function verify(protocol, hints) {
  const cursors = [["seed"], ["next"], ["next"], []];
  const bodies = [
    "retry: 99999999999999999999\nid: next\ndata: first\n\nid: unfinished\n",
    ": heartbeat\nretry: +1\n\n",
    "retry: 0\nid:\ndata: reset\n\n",
    null,
  ];
  const seen = [], gaps = [];
  const sessions = new Set();
  let error, previous;
  const handle = (request, response) => {
    try {
      const idx = seen.length;
      assert.ok(idx < bodies.length, "unexpected reconnect after 204");
      assert.equal(request.socket.servername, "localhost");
      assert.equal(request.httpVersionMajor, protocol);
      assert.equal(request.method, "GET");
      assert.equal(request.url, "/finite");
      assert.equal(request.headers.accept, "text/event-stream");
      assert.equal(request.headers.cookie, undefined);
      const ids = [];
      for (let i = 0; i < request.rawHeaders.length; i += 2) {
        if (request.rawHeaders[i].toLowerCase() === "last-event-id") {
          ids.push(request.rawHeaders[i + 1]);
        }
      }
      assert.deepEqual(ids, cursors[idx]);
      if (previous !== undefined) gaps.push(performance.now() - previous);
      seen.push(ids);
      const body = bodies[idx];
      if (body === null) {
        response.writeHead(204);
      } else {
        response.writeHead(200, {
          "Content-Type": "text/event-stream",
          "Content-Length": Buffer.byteLength(body),
        });
      }
      previous = performance.now();
      response.end(body === null ? undefined : body);
    } catch (err) {
      error = err;
      response.destroy();
    }
  };
  const peer = protocol === 2
    ? createSecureServer({ ...tls, allowHTTP1: false }, handle)
    : createServer(tls, handle);
  peer.on("session", session => {
    sessions.add(session);
    session.on("close", () => sessions.delete(session));
  });
  peer.listen(0, "127.0.0.1");
  await once(peer, "listening");
  try {
    const args = [
      hints ? "--tls-subscribe-hints-ca" : "--tls-subscribe-ca",
      join(directory, "ca.pem"), String(peer.address().port), "seed",
    ];
    const { stdout, stderr } = await run(binary, args, { timeout: 7000 });
    assert.equal(stderr, "");
    assert.deepEqual(seen, cursors, "reopen after idle EOF and empty ID, stop at 204");
    assert.equal(stdout, "next: first\n: reset\nresponses: 4\ncursor: (none)\nserver stopped\n");
    // Allow for clock granularity. Completion within the enclosing deadline also rules
    // out an unbounded peer-selected sleep. No tight upper timing assertions.
    assert.ok(gaps.every(ms => ms >= 15), "reconnected without the configured delay");
    if (hints) {
      assert.ok(gaps[0] >= 170 && gaps[1] >= 170, "bounded hint did not persist across invalid control input");
    }
    console.log(`verified HTTPS/${protocol}: four same-URL responses, idle EOF, cursor resume/reset, ${hints ? "bounded retry hints" : "fixed delay"} and terminal 204`);
  } catch (err) {
    throw error ?? err;
  } finally {
    for (const session of sessions) session.destroy();
    if (protocol === 1) peer.closeAllConnections();
    await new Promise(resolve => peer.close(resolve));
  }
}
for (const protocol of [1, 2]) {
  await verify(protocol, false);
  await verify(protocol, true);
}
