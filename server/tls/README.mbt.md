# shanhai/server/tls

Server-side TLS implemented directly on OpenSSL through memory BIOs.

- No OpenSSL headers at build time and no `-lssl` at link time: `libssl` is
  resolved with `dlopen` at first use.
- The state machine never blocks. `feed` pushes ciphertext in, `drain` pulls
  ciphertext out, and `handshake` / `read_some` / `write_some` advance one step.

```moonbit nocheck
let ctx = Context::new("cert.pem", "key.pem")
let tls = Conn::new(ctx)
match tls.handshake() {
  Done => ()       // app data may flow
  NeedMore => ()   // feed more ciphertext
  NeedWrite => ()  // send drained ciphertext
  Failed => ()
}
```

The binding is verified end to end against `curl` over TLS 1.3.

## One certificate per name

A context holds one certificate by default. `Context::add_host` registers
another one for a virtual host: a client that sends that name in the TLS
server-name extension (SNI) gets that certificate, and every other name keeps
the default.

```moonbit nocheck
let ctx = Context::new("cert.pem", "key.pem")
ctx.add_host("alt.localhost", "alt_cert.pem", "alt_key.pem")
```

The name is reduced to a host identity first (`@http.normalize_host`), so
`ALT.LOCALHOST` and `alt.localhost` are one host, and a name that cannot be a
host is refused with `TlsError::BadHost`. A host that is already registered is
refused the same way, and a certificate that cannot be loaded is reported as
`TlsError::BadCredentials`.

The match is exact: ASCII case folded, one trailing dot ignored, no wildcards.
A wildcard certificate is the simpler answer — serve it as the default. The
registry is per context and read-only after startup, so several processes can
share a listener with `SO_REUSEPORT`.

The server side is `server.run_tls_with_context`, which is the one TLS serve
body; `server.run_tls` builds a default context and delegates to it.

```moonbit nocheck
server.run_tls_with_context(app, ctx, config=server.Config::new(port=8443))
```

