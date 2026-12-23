import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { once } from "node:events";
import { readFileSync } from "node:fs";
import { createServer } from "node:https";
import { join } from "node:path";
import { promisify } from "node:util";

const [binary, directory, mode] = process.argv.slice(2);
const batches = mode === "--batches";
const token = "owned-sse-fixture.v1_~+/=";
const run = promisify(execFile);
const observations = [];
let failure;
const peer = createServer({
  key: readFileSync(join(directory, "server.key")),
  cert: readFileSync(join(directory, "server.pem")),
}, (request, response) => {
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
peer.listen(0, "127.0.0.1");
await once(peer, "listening");
try {
  const args = [batches ? "--tls-batches-ca" : "--tls-ca", join(directory, "ca.pem"), String(peer.address().port)];
  const options = {
    env: { PATH: process.env.PATH, SHANHAI_SSE_BEARER: token },
    timeout: 5000,
  };
  if (batches) {
    const batch = await run(binary, args, options);
    assert.equal(batch.stderr, "");
    assert.equal(batch.stdout,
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
  console.log(batches ? "Verified two authenticated HTTPS SSE batches and confirmed stop" :
    "Verified HTTPS SSE bearer authorization and exact same-URL cursor resume");
} catch (error) {
  throw failure ?? error;
} finally {
  peer.closeAllConnections();
  await new Promise((resolve) => peer.close(resolve));
}
