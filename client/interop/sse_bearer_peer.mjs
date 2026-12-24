import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createSecureServer } from "node:http2";
import { createServer } from "node:https";
import { join } from "node:path";
import { promisify } from "node:util";

const [binary, directory, mode] = process.argv.slice(2);
const terminal = mode === "--h2-terminal";
const checkpointLimit = mode === "--h2-checkpoint-limit";
const h2 = terminal || checkpointLimit || mode === "--h2-batches";
const batches = mode === "--batches" || h2;
const token = "owned-sse-fixture.v1_~+/=";
const run = promisify(execFile);
const observations = [];
let failure;
const tls = {
  key: readFileSync(join(directory, "server.key")),
  cert: readFileSync(join(directory, "server.pem")),
};
const peer = h2 ? createSecureServer({ ...tls, allowHTTP1: false }) :
  createServer(tls, (request, response) => {
  try {
    const first = observations.length === 0;
    assert.ok(observations.length < 2);
    assert.equal(request.method, "GET");
    assert.equal(request.url, "/finite");
    assert.equal(request.socket.servername, "localhost");
    assert.equal(request.httpVersion, "1.1");
    assert.deepEqual(request.headersDistinct["last-event-id"], first ? undefined : ["next"]);
    assert.ok(request.headersDistinct.authorization?.length === 1 &&
      request.headersDistinct.authorization[0] === "Bearer " + token,
    "expected one exact fixture authorization header");
    assert.equal(request.headers.accept, "text/event-stream");
    observations.push(request.url);
    const body = first ? "id: next\ndata: authenticated first\n\n" :
      "id: final\ndata: authenticated resume\n\n";
    response.writeHead(200, {
      "Content-Type": "text/event-stream",
      "Content-Length": Buffer.byteLength(body),
    });
    response.end(body);
  } catch (error) {
    failure = error;
    response.destroy();
  }
});
const sessions = new Set();
let connections = 0;
if (h2) {
  peer.on("session", (session) => {
    sessions.add(session);
    connections += 1;
    session.on("close", () => sessions.delete(session));
  });
  peer.on("stream", (stream, headers, flags, rawHeaders) => {
    try {
      const first = observations.length === 0;
      assert.ok(observations.length < 2);
      assert.equal(stream.session.alpnProtocol, "h2");
      assert.equal(stream.session.socket.servername, "localhost");
      assert.equal(headers[":method"], "GET");
      assert.equal(headers[":scheme"], "https");
      assert.equal(headers[":authority"], `localhost:${peer.address().port}`);
      assert.equal(headers[":path"], "/finite");
      assert.equal(headers.accept, "text/event-stream");
      assert.equal(headers["accept-encoding"], "identity");
      assert.equal(headers.cookie, undefined);
      assert.equal(headers.connection, undefined);
      assert.ok((flags & 1) !== 0, "expected a bodyless request END_STREAM");
      const values = (name) => {
        const result = [];
        for (let index = 0; index < rawHeaders.length; index += 2) {
          if (rawHeaders[index] === name) result.push(rawHeaders[index + 1]);
        }
        return result;
      };
      const authorization = values("authorization");
      assert.ok(authorization.length === 1 &&
        authorization[0] === "Bearer " + token,
      "expected one exact fixture authorization header");
      assert.deepEqual(values("last-event-id"), first ? [] : ["next"]);
      observations.push(headers[":path"]);
      if (terminal && !first) {
        // End this catch-up response in HEADERS, with no DATA or length.
        stream.respond({ ":status": 204 }, { endStream: true });
        return;
      }
      stream.respond({ ":status": 200, "content-type": "text/event-stream" });
      if (checkpointLimit && !first) {
        // A complete valid UTF-8 event whose ID would need 8193 header bytes.
        const id = "書".repeat(2731);
        assert.equal(Buffer.byteLength(id), 8193);
        stream.end(`id: ${id}\ndata: archive complete\n\n`);
        return;
      }
      // The first write callback completes before the second write. The
      // decoder must assemble the event across DATA and finish at END_STREAM.
      stream.write(first ? "id: ne" : "id: fi", () => {
        stream.end(first ? "xt\ndata: authenticated first\n\n" :
          "nal\ndata: authenticated resume\n\n");
      });
    } catch (error) {
      failure = error;
      stream.destroy();
    }
  });
}
peer.listen(0, "127.0.0.1");
await once(peer, "listening");
try {
  const args = [checkpointLimit ? "--tls-checkpoint-limit-ca" : terminal ? "--tls-terminal-ca" : batches ? "--tls-batches-ca" : "--tls-ca", join(directory, "ca.pem"), String(peer.address().port)];
  const options = {
    env: { PATH: process.env.PATH, SHANHAI_SSE_BEARER: token },
    timeout: 5000,
  };
  if (batches) {
    const batch = await run(binary, args, options);
    assert.equal(batch.stderr, "");
    assert.equal(batch.stdout, checkpointLimit ?
      "authenticated first\ncheckpoint: next\narchive complete\nno progress: next\n" : terminal ?
      "authenticated first\ncheckpoint: next\nno progress: next\n" :
      "authenticated first\ncheckpoint: next\nauthenticated resume\ncheckpoint: final\nconfirmed stop: final\n");
  } else {
    const first = await run(binary, args, options);
    assert.equal(first.stderr, "");
    assert.equal(first.stdout, "authenticated first\ncursor: next\n");
    const cursor = first.stdout.trimEnd().split("\n").at(-1).slice("cursor: ".length);
    const resumed = await run(binary, [...args, cursor], options);
    assert.equal(resumed.stderr, "");
    assert.equal(resumed.stdout, "authenticated resume\ncursor: final\n");
  }
  assert.deepEqual(observations, ["/finite", "/finite"]);
  if (h2) assert.equal(connections, 2, "expected one fresh session per batch");
  console.log(checkpointLimit ? "Verified HTTPS/2 event delivery without confirming an unusable 8193-byte cursor; saved cursor retained" :
    terminal ? "Verified HTTPS/2 terminal SSE 204 and preserved confirmed cursor" :
    h2 ? "Verified two authenticated HTTPS/2 SSE batches and confirmed stop" :
    batches ? "Verified two authenticated HTTPS/1.1 SSE batches and confirmed stop" :
    "Verified HTTPS SSE bearer authorization and exact same-URL cursor resume");
} catch (error) {
  throw failure ?? error;
} finally {
  if (h2) {
    for (const session of sessions) session.destroy();
  } else {
    peer.closeAllConnections();
  }
  await new Promise((resolve) => peer.close(resolve));
}
