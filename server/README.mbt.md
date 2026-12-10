# shanhai/server

The async runtime side of the framework: accept connections and drive HTTP.

```moonbit nocheck
@server.run(app, config=@server.Config::new(host="127.0.0.1", port=8080))
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

- `Connection` owns one byte buffer, parses heads, reads bodies according to
  framing, and writes responses.
- The driver keeps connections alive per HTTP/1.1 rules and stops on
  `Connection: close`.
- `Transport` abstracts plaintext TCP and TLS so the same driver serves both.
- `Config` carries host, port, max connections, and head limits.
- `ScriptedTransport` is the in-process byte seam for driver tests:

```moonbit nocheck
let scripted = @server.ScriptedTransport::new(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
let transport : &@server.Transport = scripted
let conn = @server.Connection::new(transport)
@server.serve_connection(app, conn, @server.Config::new())
let response = scripted.written()
let closed = scripted.is_closed()
```

`new(input)` feeds the request bytes, `written()` returns the response bytes,
and `is_closed()` observes close propagation. Because `read_some` never blocks,
it covers byte-level protocol behaviour and the `Config::limits` head and body
caps; head, idle, and body timeouts, `max_connections`, `reuse_port`, and
`http2` need a blocking transport or a real port. It is not a `serve_h2` seam.
