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
