// Independently verify HTTP/1.1 and HTTP/2 trailing fields over owned HTTPS.
import assert from "node:assert/strict";
import fs from "node:fs";
import https from "node:https";
import http2 from "node:http2";
import tls from "node:tls";

const [portArg, caFile] = process.argv.slice(2);
const port = Number(portArg);
const ca = fs.readFileSync(caFile);
const expectedBody = "catalog: available\narchive: available\n";
const path = "/report";
const options = { host: "127.0.0.1", port, servername: "localhost", ca };

await new Promise((resolve, reject) => {
  const req = https.get({
    ...options, path, agent: false,
    headers: { TE: "trailers", Connection: "TE, close" },
  }, (res) => {
    (async () => {
      assert.equal(res.socket.authorized, true);
      assert.equal(res.httpVersion, "1.1");
      assert.equal(res.statusCode, 200);
      assert.equal(res.headers["trailer"], "x-report-rows");
      assert.equal(res.headers["transfer-encoding"], "chunked");
      assert.equal(res.headers["x-report-rows"], undefined);
      assert.equal(res.headers["content-length"], undefined);
      let body = "";
      for await (const chunk of res) body += chunk;
      assert.equal(body, expectedBody);
      assert.equal(res.complete, true);
      assert.deepEqual(res.rawTrailers, ["x-report-rows", "2"]);
    })().then(resolve, reject);
  });
  req.on("error", reject);
});
console.log("verified HTTPS/1.1 body then one chunked trailer");

const session = http2.connect(`https://localhost:${port}`, {
  createConnection: () => tls.connect({ ...options, ALPNProtocols: ["h2"] }),
});
try {
  const req = session.request({ ":path": path });
  let initial;
  let body = "";
  let trailers = 0;
  req.setEncoding("utf8");
  req.on("response", (head) => { initial = head; });
  req.on("data", (chunk) => { body += chunk; });
  req.on("trailers", (fields) => {
    assert.equal(body, expectedBody);
    assert.deepEqual(Object.entries(fields), [["x-report-rows", "2"]]);
    trailers++;
  });
  await new Promise((resolve, reject) => {
    req.once("end", resolve);
    req.once("error", reject);
    session.once("error", reject);
  });
  assert.equal(session.socket.authorized, true);
  assert.equal(session.alpnProtocol, "h2");
  assert.equal(initial[":status"], 200);
  assert.equal(initial.trailer, "x-report-rows");
  assert.equal(initial["x-report-rows"], undefined);
  assert.equal(initial["content-length"], undefined);
  assert.equal(trailers, 1);
  assert.equal(body, expectedBody);
} finally {
  session.destroy();
}
console.log("verified HTTPS/2 body then one terminal trailer HEADERS");
