// Verify the public host entry point with an independent HTTP client on loopback.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { readFile } from "node:fs/promises";
import { startOrdersHost } from "./host.mjs";

const run = promisify(execFile);
const wasm = await readFile(process.argv[2]);
const module = await WebAssembly.compile(wasm);
assert.deepEqual(WebAssembly.Module.imports(module), [
  { module: "orders", name: "code_at", kind: "function" },
]);
assert.ok(WebAssembly.Module.exports(module).some(
  ({ name, kind }) => name === "order_id" && kind === "function",
));
const server = await startOrdersHost(wasm);
try {
  const origin = `http://127.0.0.1:${server.address().port}`;
  const cases = [
    ["GET", "/orders/42?view=brief", "200", "orders/42\n"],
    ["GET", "/orders/7", "200", "orders/7\n"],
    ["GET", "/orders/101", "422", "invalid order id\n"],
    ["GET", "/items/42", "404", "not found\n"],
    ["POST", "/orders/42", "405", "method not allowed\n"],
  ];
  for (const [method, path, status, body] of cases) {
    const { stdout } = await run("curl", [
      "--disable", "--silent", "--show-error", "--max-time", "4", "--noproxy", "*",
      "--request", method, "--write-out", "%{http_code}", origin + path,
    ], { timeout: 6000 });
    assert.equal(stdout, body + status, `${method} ${path}`);
  }
  console.log(`PASS Wasm guest and Node HTTP host: ${cases.length} curl exchanges`);
} finally {
  await new Promise((ok, fail) => server.close(error => error ? fail(error) : ok()));
}
