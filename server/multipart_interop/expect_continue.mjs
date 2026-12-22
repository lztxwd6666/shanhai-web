import assert from "node:assert/strict";
import http from "node:http";

const endpoint = new URL(`http://${process.argv[2]}/upload`);
assert.equal(endpoint.hostname, "127.0.0.1");
const boundary = "shanhai-continue";
const body = Buffer.from(
  `--${boundary}\r\nContent-Disposition: form-data; name="title"\r\n\r\ncafé\r\n` +
  `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="notes.txt"\r\n` +
  `Content-Type: text/plain\r\n\r\nmaps\r\n\r\n--${boundary}--\r\n`,
);
let continued = false;
await new Promise((resolve, reject) => {
  const req = http.request(endpoint, {
    method: "POST",
    agent: false,
    headers: {
      Expect: "100-continue",
      "Content-Type": `multipart/form-data; boundary=${boundary}`,
      "Content-Length": body.length,
    },
  }, async (response) => {
    try {
      assert.equal(continued, true);
      assert.equal(response.statusCode, 200);
      let text = "";
      response.setEncoding("utf8");
      for await (const chunk of response) {
        text += chunk;
        assert.ok(text.length <= "accepted".length);
      }
      assert.equal(text, "accepted");
      resolve();
    } catch (error) {
      req.destroy();
      reject(error);
    }
  });
  req.once("error", reject);
  req.setTimeout(2000, () => req.destroy(new Error("upload or interim response timed out")));
  req.once("continue", () => {
    continued = true;
    req.end(body);
  });
  // Hand over only the headers; the attachment is sent by the continue callback.
  req.flushHeaders();
});
console.log("verified HTTP/1.1 100 Continue before multipart upload and exact final receipt");
