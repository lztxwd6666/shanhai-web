# shanhai/http

Wire types and pure codecs for HTTP/1.x: methods, statuses, headers, request
heads, body framing, and URI percent coding.

Nothing here opens a socket or performs IO. Everything compiles on every
backend, which is what lets the same parser serve a TCP server, a test
harness, and a `wasm-gc` client.

```moonbit nocheck
///|
fn example() -> Unit raise {
  let raw = b"GET /greet?name=ada HTTP/1.1\r\nHost: example.com\r\n\r\n"
  match parse_head(raw, limits=default_limits) {
    Parsed::Complete(req, _consumed) => {
      println(req.path()) // /greet
      let q = Query::parse(req.query_string().unwrap_or(""))
      println(q.get("name")) // Some("ada")
    }
    Parsed::Incomplete => println("need more bytes")
  }
}
```

## Limits

Every parser accepts an explicit `Limits` value. Defaults match actix-web /
nginx / Go and are defined once in `parse.mbt`:

| knob | default | meaning |
|---|---|---|
| `head` | 16 KiB | request line + all header lines |
| `fields` | 100 | header field count |
| `line` | 8 KiB | a single header line |

## Framing

`framing_of` rejects a message carrying both `Content-Length` and
`Transfer-Encoding`; that ambiguity is the request-smuggling class, not a
compatibility problem to paper over.
