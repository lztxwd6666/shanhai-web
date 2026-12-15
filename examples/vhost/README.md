# vhost

One loopback TLS listener demonstrates two separate things: SNI selects a
certificate for each name at handshake time, and a route group with a
`HostGuard` controls which HTTP host can reach `/alt/`.

## Run

From the repository root, enable the two-certificate mode:

```bash
VHOST_MODE=context moon run examples/vhost --target native
```

Without `VHOST_MODE=context` the example uses one certificate, so it does not
demonstrate SNI certificate selection.

## Verify

In a second terminal at the repository root, use `--resolve` to reach the
same loopback port with two different TLS and HTTP hostnames. Use
`--cacert` to trust only the fixture for the name you are checking.

The default certificate serves `localhost`. This prints `host=localhost`:

```bash
curl -fsS --noproxy localhost \
  --cacert server/tls/test_fixtures/cert.pem \
  --resolve localhost:8443:127.0.0.1 https://localhost:8443/
```

The alternate certificate serves `alt.localhost` and its host guard allows
the request to `/alt/`. This prints `alt host`:

```bash
curl -fsS --noproxy alt.localhost \
  --cacert server/tls/test_fixtures/alt_cert.pem \
  --resolve alt.localhost:8443:127.0.0.1 https://alt.localhost:8443/alt/
```

The same path on `localhost` does not match the host guard. This prints
`404`:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --noproxy localhost \
  --cacert server/tls/test_fixtures/cert.pem \
  --resolve localhost:8443:127.0.0.1 https://localhost:8443/alt/
```

These certificates are shared test fixtures for the local demonstration
only. Use your own certificates and a trusted chain when deploying.

## Settings

| Variable | Meaning |
|---|---|
| `VHOST_MODE` | `context` selects certificates by name (SNI); `default` or unset uses one certificate |
| `VHOST_PORT` | bind port (default `8443`; use the same port in the curl commands) |
| `VHOST_HOST` | bind address (default `127.0.0.1`) |
| `VHOST_CERT` / `VHOST_KEY` | the default certificate and key |
| `VHOST_ALT_CERT` / `VHOST_ALT_KEY` | the second certificate and key, used in `context` mode |
| `VHOST_ALT_HOST` | the name of the second host (default `alt.localhost`) |
