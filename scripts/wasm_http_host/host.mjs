// Node owns HTTP and calls the guest once per GET. No native Shanhai server here.
import http from "node:http";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const errors = new Map([[400, "bad target"], [404, "not found"], [422, "invalid order id"]]);

export async function startOrdersHost(bytes) {
  // A JS string crosses as an opaque externref. Neither side knows object layout.
  const { instance } = await WebAssembly.instantiate(bytes, {
    orders: { code_at: (target, index) => target.charCodeAt(index) },
  });
  const server = http.createServer((req, res) => {
    res.setHeader("Content-Type", "text/plain; charset=utf-8");
    if (req.method !== "GET") {
      req.resume();
      res.writeHead(405, { Allow: "GET" }).end("method not allowed\n");
      return;
    }
    const id = instance.exports.order_id(req.url, req.url.length);
    if (id < 0) {
      const status = -id;
      res.writeHead(status).end(errors.get(status) + "\n");
    } else {
      res.end(`orders/${id}\n`);
    }
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  return server;
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const server = await startOrdersHost(await readFile(process.argv[2]));
  console.log(`http://127.0.0.1:${server.address().port}`);
}
