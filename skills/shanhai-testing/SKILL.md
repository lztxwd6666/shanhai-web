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
moon coverage analyze -p shanhai/shanhai/<package> -- -f caret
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
    @http.Chunked::Incomplete => ()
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

Use a scripted transport instead of a socket (see `server/driver_test.mbt`):

```moonbit
struct ScriptedTransport { /* input, pos, output, closed */ }
pub impl Transport for ScriptedTransport with fn read_some(self, max_len~) { ... }
pub impl Transport for ScriptedTransport with fn write_all(self, data) { ... }
pub impl Transport for ScriptedTransport with fn close(self) { ... }
```

Drive the real `serve_connection` and assert on the bytes written. This covers
keep-alive, pipelining, chunked bodies, and error responses without network
flakiness.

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
