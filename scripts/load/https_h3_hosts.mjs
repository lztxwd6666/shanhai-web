// Verify host-routed HTTPS/1.1 and HTTPS/2 using Node's independent clients.
import assert from "node:assert/strict";
import fs from "node:fs";
import https from "node:https";
import http2 from "node:http2";
import tls from "node:tls";

const [portArg, caFile] = process.argv.slice(2);
const port = Number(portArg);
const ca = fs.readFileSync(caFile);
for (const [name, label] of [
  ["localhost", "main"],
  ["alt.localhost", "alternate"],
  ["books.catalog.localhost", "catalog"],
  ["staff.catalog.localhost", "staff"],
]) {
  const authority = `${name}:${port}`;
  const expectedAlt = label === "alternate" ? "clear" : `h3=":${port}"; ma=60`;
  const connection = { host: "127.0.0.1", port, servername: name, ca };
  const response = await new Promise((resolve, reject) => {
    const req = https.get({
      ...connection, path: "/catalog", agent: false, headers: { Host: authority },
    }, resolve);
    req.once("error", reject);
  });
  assert.equal(response.socket.authorized, true);
  assert.equal(response.httpVersion, "1.1");
  assert.equal(response.statusCode, 200);
  assert.equal(response.headers["x-wire-protocol"], "HTTP/1.1");
  assert.equal(response.headers["alt-svc"], expectedAlt);
  let body = "";
  for await (const chunk of response) body += chunk;
  assert.equal(body, label);

  const session = http2.connect(`https://${authority}`, {
    createConnection: () => tls.connect({ ...connection, ALPNProtocols: ["h2"] }),
  });
  try {
    const req = session.request({ ":path": "/catalog" });
    let head;
    req.on("response", (headers) => { head = headers; });
    body = "";
    for await (const chunk of req) body += chunk;
    assert.equal(session.socket.authorized, true);
    assert.equal(session.alpnProtocol, "h2");
    assert.equal(head[":status"], 200);
    assert.equal(head["x-wire-protocol"], "HTTP/2");
    assert.equal(head["alt-svc"], expectedAlt);
    assert.equal(body, label);
  } finally {
    session.destroy();
  }
  console.log(`verified ${name} HTTPS/1.1 + HTTPS/2 app=${label}; Alt-Svc=${expectedAlt}`);
}
