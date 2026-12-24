# Let a Node HTTP host call Shanhai on Wasm

Run a socket-free MoonBit route behind an ordinary HTTP listener. Node accepts
the request and frames the response; the compiled guest splits the target with
`@http`, matches a decimal `/orders/{id}` segment with `@router`, and validates the ID
(1–100) with `@validation`. No package installation or registry access is needed
in a configured Shanhai checkout.

From the repository root, with the MoonBit toolchain, Node and curl on PATH:

```sh
target=wasm   # or: target=wasm-gc (verified on Node 24)
moon build scripts/wasm_http_host --target "$target" --release --frozen --deny-warn
guest="_build/$target/release/build/scripts/wasm_http_host/wasm_http_host.wasm"
node scripts/wasm_http_host/verify.mjs "$guest"
```

The verifier starts the same host used below on an OS-assigned loopback port,
sends five requests using curl, checks each response body and status, and
closes the server. To try the host yourself, run:

```sh
node scripts/wasm_http_host/host.mjs "$guest"
# In another terminal, replace PORT with the port printed above:
curl 'http://127.0.0.1:PORT/orders/42?view=brief'
# orders/42
```

The guest accepts visible ASCII targets of at most 1,024 characters. Its only
host import reads one character of an opaque target string; the host calls the
exported `order_id` once per GET. There is no shared request state and no
dependency on MoonBit's memory layout. The guest returns an ID or a negative
HTTP status; Node writes the body and rejects non-GET methods. This example
does not run Shanhai's native server, open sockets from Wasm, process request
bodies, or promise support for WASI HTTP or edge runtimes.
