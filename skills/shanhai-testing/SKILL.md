---
name: shanhai-testing
description: Testing patterns for Shanhai: byte-exact codec tests, truncated-input tests, scripted-transport driver tests, and TLS tests. Use when writing or fixing tests for the Shanhai framework or an app built on it.
---

# Testing Shanhai

## Commands

```bash
moon test  --target native
moon test  --target native --release
moon check --target native --deny-warn
moon coverage analyze -p lztxwd6666/shanhai-web/<package> -- -f caret
```

## What to test, by layer

### Pure codecs (`http`, `router`, `files`, `ws`, `sse`)

- **Byte-exact.** Assert on the serialized bytes, not only the parsed struct.
  Whitespace and field ordering are part of the contract.
- **Truncation.** Split input at every awkward boundary and assert `Incomplete`
  (never a wrong answer).
- **Rejection.** Feed malformed and hostile input: no colon in a header line,
  both framing headers, non-ASCII bytes, oversized fields, `..` segments.

```moonbit
test "chunked decode incomplete" {
  match @http.decode_chunked(b"5\r\nhel", max_body=1024) {
    @http.Chunked::Incomplete(_, _) => ()
    @http.Chunked::Done(_, _) => fail("expected incomplete")
  }
}
```

### Framework (`web`)

- Build a `Request` with `@http.Request::new` and wrap it with `@web.Request::new`.
- Check resolution outcomes (`Found` / `MethodNotAllowed` / `NotFound`) and the
  exact response status and headers.
- Middleware ordering is observable: record events from each layer and assert
  the outside-in order.

### Server (`server`)

Use `@server.ScriptedTransport` instead of a socket. It is defined in
`server/scripted_transport.mbt`; pass it a fixed request byte sequence, wrap it
in `@server.Connection`, and drive the real `@server.serve_connection`:

```moonbit
let scripted = @server.ScriptedTransport::new(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
let transport : &@server.Transport = scripted
let conn = @server.Connection::new(transport)
@server.serve_connection(app, conn, @server.Config::new()) catch {
  _ => ()
}
let response_bytes = scripted.written() // everything written so far
let closed = scripted.is_closed()       // close propagated to the transport
```

Assert on `written()`. This covers keep-alive, pipelining, chunked bodies, the
header and body limits, and error responses without network flakiness. Because
`read_some` never blocks, it does not cover head, idle, or body timeouts,
`max_connections`, `reuse_port`, or `http2`; those need a blocking `Transport`
or a real socket. It is not a `serve_h2` seam.

### TLS (`server/tls_tests`)

- Load a real certificate and key from `server/tls/test_fixtures`.
- Assert bad credentials are rejected with `BadCredentials`.
- Assert `handshake()` returns `NeedMore` before any client bytes.

## Common pitfalls

- **Async tests need the package to import `moonbitlang/core/async`** even if it
  only uses it from tests. Add it under `import { ... } for "test"`.
- **`assert_eq` on `Option[T]` requires `Debug`/`Eq` on `T`.** Derive both on
  your types, or assert with `is Some(_)` / `is None`.
- **`try x catch { ... }` is an expression**; `try?` was removed from the
  language. Use `try Ok(x) catch { e => Err(e) }` when you need a `Result`.
- **Test helpers do not need `async`** unless they actually suspend. A helper
  annotated `async` without a suspension point is an `unused_async` warning, and
  `--deny-warn` fails CI.
