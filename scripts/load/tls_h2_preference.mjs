// Verify the server selects h2 even when a trusted client offers HTTP/1.1 first.
import assert from "node:assert/strict";
import fs from "node:fs";
import http2 from "node:http2";
import https from "node:https";
import tls from "node:tls";

const [port, hostname, caPath, expected, protocol = "h2", expectedWire] = process.argv.slice(2);
assert.ok(["localhost", "alt.localhost", "books.catalog.localhost", "staff.catalog.localhost"].includes(hostname));
assert.ok(["http/1.1", "h2"].includes(protocol));
const socket = tls.connect({
  host: "127.0.0.1",
  port: Number(port),
  servername: hostname,
  ca: fs.readFileSync(caPath),
  rejectUnauthorized: true,
  ALPNProtocols: protocol === "h2" ? ["http/1.1", "h2"] : ["http/1.1"],
});
let session;
const deadline = setTimeout(() => {
  const error = new Error("verified TLS request timed out");
  if (session) session.destroy(error);
  else socket.destroy(error);
}, 4000);

try {
  await new Promise((resolve, reject) => {
    socket.once("error", reject);
    socket.once("secureConnect", resolve);
  });
  assert.equal(socket.authorized, true);
  assert.equal(socket.alpnProtocol, protocol);
  if (protocol === "http/1.1") {
    const agent = new https.Agent();
    agent.createConnection = () => socket;
    try {
      await new Promise((resolve, reject) => {
        const req = https.get({ hostname, port: Number(port), path: "/", agent }, (res) => {
          let body = "";
          res.setEncoding("utf8");
          res.once("error", reject);
          res.on("data", (chunk) => {
            body += chunk;
            if (body.length > 128) req.destroy(new Error("unexpected body size"));
          });
          res.on("end", () => {
            try {
              assert.equal(res.httpVersion, "1.1");
              assert.equal(res.statusCode, 200);
              if (expectedWire) assert.equal(res.headers["x-wire-protocol"], expectedWire);
              assert.equal(body, expected);
              resolve();
            } catch (error) {
              reject(error);
            }
          });
        });
        req.once("error", reject);
      });
      console.log(`${hostname}: verified HTTP/1.1 200 ${expected}`);
    } finally {
      agent.destroy();
    }
  } else {
    session = http2.connect(`https://${hostname}:${port}`, {
      createConnection: () => socket,
    });
    await new Promise((resolve, reject) => {
      session.once("error", reject);
      const req = session.request({ ":method": "GET", ":path": "/" });
      req.once("error", reject);
      let status;
    let wire;
      let body = "";
      req.setEncoding("utf8");
      req.on("response", (headers) => { status = headers[":status"]; wire = headers["x-wire-protocol"]; });
      req.on("data", (chunk) => {
        body += chunk;
        if (body.length > 128) req.destroy(new Error("unexpected body size"));
      });
      req.on("end", () => {
        try {
          assert.equal(status, 200);
          if (expectedWire) assert.equal(wire, expectedWire);
          assert.equal(body, expected);
          resolve();
        } catch (error) {
          reject(error);
        }
      });
      req.end();
    });
    console.log(`${hostname}: verified h2 200 ${expected} after offering http/1.1 first`);
  }
} finally {
  clearTimeout(deadline);
  if (session) session.destroy();
  else socket.destroy();
}
