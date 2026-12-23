// Send normal terminal upload metadata with Node's independent H1 and H2 APIs.
import assert from "node:assert/strict";
import fs from "node:fs";
import https from "node:https";
import http2 from "node:http2";
import tls from "node:tls";

const [portArg, caFile] = process.argv.slice(2);
const port = Number(portArg);
const ca = fs.readFileSync(caFile);
const opts = { host: "127.0.0.1", port, servername: "localhost", ca };
const path = "/report-completion";
const body = "oak\nmaple\n";
const expected = body + "trailers=2\ninitial=absent\n";
const response = await new Promise((resolve, reject) => {
  const req = https.request({
    ...opts, path, method: "POST", agent: false,
    headers: { Trailer: "X-Report-Rows" },
  }, resolve);
  req.once("error", reject);
  req.write("oak\n");
  req.addTrailers({ "X-Report-Rows": "2" });
  req.end("maple\n");
});
assert.equal(response.socket.authorized, true);
assert.equal(response.httpVersion, "1.1");
assert.equal(response.statusCode, 200);
let receipt = "";
for await (const chunk of response) receipt += chunk;
assert.equal(receipt, expected);
console.log("verified HTTPS/1.1 chunked request trailer and separate initial fields");

const session = http2.connect(`https://localhost:${port}`, {
  createConnection: () => tls.connect({ ...opts, ALPNProtocols: ["h2"] }),
});
try {
  const req = session.request({
    ":path": path, ":method": "POST", trailer: "x-report-rows",
    "content-length": Buffer.byteLength(body),
  }, { waitForTrailers: true });
  req.once("wantTrailers", () => req.sendTrailers({ "x-report-rows": "2" }));
  let status;
  req.once("response", (headers) => { status = headers[":status"]; });
  req.end(body);
  receipt = "";
  for await (const chunk of req) receipt += chunk;
  assert.equal(session.socket.authorized, true);
  assert.equal(session.alpnProtocol, "h2");
  assert.equal(status, 200);
  assert.equal(receipt, expected);
} finally {
  session.destroy();
}
console.log("verified HTTPS/2 terminal request HEADERS and separate initial fields");
