import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { createServer } from "node:http";

const ready = process.argv[2];
const id = "edition-書架-🍵";
const cursors = [undefined, id, id, undefined];
const bodies = [
  `\uFEFFid: ${id}\r\nevent: catalog\r\ndata: café\r\ndata: 茶\r\n\r\nid: unfinished\r\n`,
  "data: maps\r\n\r\n",
  "id:\r\n\r\n",
  "data: fresh\r\n\r\n",
];
let seen = 0;
const peer = createServer((request, response) => {
  try {
    const index = seen;
    assert.ok(index < bodies.length);
    assert.equal(request.method, "GET");
    assert.equal(request.url, "/events");
    assert.equal(request.headers.host, `127.0.0.1:${peer.address().port}`);
    assert.equal(request.headers.accept, "text/event-stream");
    const values = [];
    for (let i = 0; i < request.rawHeaders.length; i += 2) {
      if (request.rawHeaders[i].toLowerCase() === "last-event-id") {
        // Node exposes incoming header octets as Latin-1 strings.
        values.push(Buffer.from(request.rawHeaders[i + 1], "latin1"));
      }
    }
    const cursor = cursors[index];
    assert.deepEqual(values, cursor === undefined ? [] : [Buffer.from(cursor, "utf8")]);
    seen += 1;
    const body = Buffer.from(bodies[index], "utf8");
    response.writeHead(200, {
      "Content-Type": "text/event-stream",
      "Content-Length": body.length,
      "Connection": "close",
    });
    response.end(body, () => {
      if (seen === bodies.length) {
        peer.close(() => {
          assert.equal(seen, 4);
          console.log("Node peer: four explicit GETs, exact UTF-8 resume and reset");
        });
      }
    });
  } catch (error) {
    console.error(error);
    process.exitCode = 1;
    response.destroy();
    peer.close();
  }
});
peer.listen(0, "127.0.0.1", () => {
  writeFileSync(ready, JSON.stringify({ port: peer.address().port }));
});
