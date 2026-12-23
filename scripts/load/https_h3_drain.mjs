// One independent verified H2 report on the shared TCP/QUIC listener.
import assert from "node:assert/strict";
import { once } from "node:events";
import fs from "node:fs";
import http2 from "node:http2";
import tls from "node:tls";

const [port, ca, name = "localhost", report = "catalog report complete"] = process.argv.slice(2);
const session = http2.connect(`https://${name}:${port}`, {
  createConnection: () => tls.connect({
    host: "127.0.0.1", port: Number(port), servername: name,
    ca: fs.readFileSync(ca), rejectUnauthorized: true, ALPNProtocols: ["h2"],
  }),
});
try {
  await once(session, "connect");
  assert.equal(session.socket.authorized, true);
  assert.equal(session.alpnProtocol, "h2");
  const goaway = once(session, "goaway");
  const closed = once(session, "close");
  const req = session.request({ ":path": "/_fixture/drain" });
  let headers;
  req.on("response", (value) => { headers = value; });
  const result = (async () => {
    let body = "";
    for await (const chunk of req) body += chunk.toString("utf8");
    return body;
  })();
  const [code, last] = await goaway;
  assert.equal(code, http2.constants.NGHTTP2_NO_ERROR);
  assert.equal(last, req.id);
  console.log("verified combined H2 GOAWAY");
  assert.equal(await result, report);
  assert.equal(headers[":status"], 200);
  assert.equal(headers["alt-svc"], undefined, "the draining listener must stop advertising");
  session.close();
  await closed;
  console.log("verified combined H2 report 200");
} finally {
  session.destroy();
}
