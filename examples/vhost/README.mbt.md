# vhost

One TLS listener that serves two names. The default certificate answers every
name; `alt.localhost` gets a certificate of its own through the TLS
server-name extension (SNI). A route group behind a `HostGuard` answers only
the requests that name that host.

```
moon run examples/vhost --target native
curl -k https://127.0.0.1:8443/
curl -k --resolve alt.localhost:8443:127.0.0.1 https://alt.localhost:8443/
```

| Variable | Meaning |
|---|---|
| `VHOST_MODE` | `context` (the SNI table) or `default` (one certificate) |
| `VHOST_PORT` | bind port |
| `VHOST_HOST` | bind address |
| `VHOST_CERT` / `VHOST_KEY` | the default certificate |
| `VHOST_ALT_CERT` / `VHOST_ALT_KEY` | the certificate of the second host |
| `VHOST_ALT_HOST` | the name of the second host |

The certificates are the test fixtures shipped with `server/tls`; replace them
with your own before deploying.
