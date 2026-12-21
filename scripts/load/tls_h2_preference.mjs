// Verify the server selects h2 even when a trusted client offers HTTP/1.1 first.
import assert from "node:assert/strict";
import fs from "node:fs";
import http2 from "node:http2";
import tls from "node:tls";

const [port, hostname, caPath, expected] = process.argv.slice(2);
assert.ok(["localhost", "alt.localhost"].includes(hostname));
const socket = tls.connect({
  host: "127.0.0.1",
  port: Number(port),
  servername: hostname,
  ca: fs.readFileSync(caPath),
  rejectUnauthorized: true,
  ALPNProtocols: ["http/1.1", "h2"],
});
let session;
const deadline = setTimeout(() => {
  const error = new Error("verified h2 request timed out");
  if (session) session.destroy(error);
  else socket.destroy(error);
}, 4000);

try {
  await new Promise((resolve, reject) => {
    socket.once("error", reject);
    socket.once("secureConnect", resolve);
  });
  assert.equal(socket.authorized, true);
  assert.equal(socket.alpnProtocol, "h2");
  session = http2.connect(`https://${hostname}:${port}`, {
    createConnection: () => socket,
  });
  await new Promise((resolve, reject) => {
    session.once("error", reject);
    const req = session.request({ ":method": "GET", ":path": "/" });
    req.once("error", reject);
    let status;
    let body = "";
    req.setEncoding("utf8");
    req.on("response", (headers) => { status = headers[":status"]; });
    req.on("data", (chunk) => {
      body += chunk;
      if (body.length > 128) req.destroy(new Error("unexpected body size"));
    });
    req.on("end", () => {
      try {
        assert.equal(status, 200);
        assert.equal(body, expected);
        resolve();
      } catch (error) {
        reject(error);
      }
    });
    req.end();
  });
  console.log(`${hostname}: verified h2 200 after offering http/1.1 first`);
} finally {
  clearTimeout(deadline);
  if (session) session.destroy();
  else socket.destroy();
}
