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
