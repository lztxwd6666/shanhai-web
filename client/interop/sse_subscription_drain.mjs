// An independent secure HTTP/2 server starts each connection at zero stream
// capacity. Only after the client ACKs that setting does the server admit one
// GET or retire gracefully, without ever opening an application stream.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { constants, createSecureServer } from "node:http2";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import { promisify } from "node:util";

const [binary, directory] = process.argv.slice(2);
const run = promisify(execFile);
const options = {
  key: readFileSync(join(directory, "server.key")),
  cert: readFileSync(join(directory, "server.pem")),
  allowHTTP1: false, settings: { maxConcurrentStreams: 0 },
};

async function verify(actions, expected, description, mode = "--tls-subscribe-ca") {
  const live = new Set(), ids = new Map(), admitted = [], retired = [];
  const retiredAt = new Map();
  let firstError;
  const peer = createSecureServer(options);
  function check(fn, session) {
    try { fn(); } catch (err) {
      firstError ??= err;
      session.destroy();
    }
  }
  peer.on("session", session => {
    const idx = ids.size;
    ids.set(session, idx);
    live.add(session);
    session.on("close", () => live.delete(session));
    session.once("localSettings", settings => check(() => {
      assert.ok(idx < actions.length, "unexpected extra connection");
      assert.equal(session.alpnProtocol, "h2");
      assert.equal(session.socket.servername, "localhost");
      assert.equal(settings.maxConcurrentStreams, 0);
      if (retiredAt.has(idx - 1)) {
        assert.ok(performance.now() - retiredAt.get(idx - 1) >= 15, "replacement skipped the configured delay");
      }
      if (actions[idx] === "retire") {
        assert.equal(session.state.lastProcStreamID, 0);
        retired.push(idx);
        retiredAt.set(idx, performance.now());
        session.goaway(constants.NGHTTP2_NO_ERROR, 0);
      } else {
        session.settings({ maxConcurrentStreams: 1 });
      }
    }, session));
  });
  peer.on("stream", (stream, headers) => check(() => {
    const idx = ids.get(stream.session);
    assert.notEqual(actions[idx], "retire", "GET arrived before admission");
    assert.equal(stream.id, 1);
    assert.equal(headers[":method"], "GET");
    assert.equal(headers[":path"], "/finite");
    assert.equal(headers.accept, "text/event-stream");
    assert.equal(headers["last-event-id"], admitted.length === 0 ? "seed" : "next");
    admitted.push(idx);
    if (actions[idx] === "cancel") {
      stream.close(constants.NGHTTP2_CANCEL);
    } else if (actions[idx] === "stop") {
      stream.respond({ ":status": 204 }, { endStream: true });
    } else {
      const body = admitted.length === 1 ? "id: next\ndata: one\n\n" : ": idle\n\n";
      stream.respond({ ":status": 200, "content-type": "text/event-stream",
                       "content-length": String(Buffer.byteLength(body)) });
      stream.end(body);
    }
  }, stream.session));
  peer.listen(0, "127.0.0.1");
  await once(peer, "listening");
  try {
    const args = [mode, join(directory, "ca.pem"), String(peer.address().port)];
    if (mode !== "--tls-batches-ca") args.push("seed");
    if (expected === null) {
      await assert.rejects(run(binary, args, { timeout: 7000 }), err =>
        !err.killed && err.code !== 0 && err.stdout === "" && /client\.ClientError\.Io\s*$/.test(err.stderr));
    } else {
      const { stdout, stderr } = await run(binary, args, { timeout: 7000 });
      assert.equal(stderr, "");
      assert.equal(stdout, expected);
    }
    if (firstError) throw firstError;
    assert.equal(ids.size, actions.length);
    assert.deepEqual(retired, actions.flatMap((a, i) => a === "retire" ? [i] : []));
    assert.deepEqual(admitted, actions.flatMap((a, i) => a === "retire" ? [] : [i]));
    console.log("verified HTTPS/2: " + description);
  } catch (err) { throw firstError ?? err; }
  finally {
    for (const session of live) session.destroy();
    await new Promise(resolve => peer.close(resolve));
  }
}
await verify(["event", "retire", "stop"],
  "next: one\nresponses: 2\ncursor: next\nserver stopped\n",
  "three sessions, two admitted GETs; no GET on the retired session, cursor resumed once");
await verify(["retire", "event", "idle", "idle", "idle", "idle"],
  "next: one\nresponses: 5\ncursor: next\nresponse limit\n",
  "six-dial ceiling retained; five responses counted");
await verify(["retire", "retire"], null,
  "two fresh sessions, no admitted GET; a second retirement raises, with no third dial");
await verify(["cancel"], null,
  "a reset after an admitted GET raises and is never retried");
await verify(["retire"], null, "one-response GET does not replace the connection", "--tls-ca");
await verify(["retire"], null, "confirmed batches do not replace the connection", "--tls-batches-ca");
