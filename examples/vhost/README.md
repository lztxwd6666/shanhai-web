# vhost

One loopback TLS listener demonstrates two separate things: SNI selects a
certificate for each name at handshake time, and the HTTP hostname determines
how requests are routed.

## Run

From the repository root, enable two certificates and use a single application:

```bash
VHOST_MODE=context moon run examples/vhost --target native
```

In `context` mode both HTTP hosts use the same app. A route group with a
`HostGuard` controls which host can reach `/alt/`. The default mode (unset or
`default`) uses one certificate. See below for separate host applications.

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

## Verify separate applications

Stop the previous process before reusing its port, then run from the repository
root:

```bash
VHOST_MODE=host-router moon run examples/vhost --target native
```

SNI still selects the certificates. After TLS, `HostRouter` selects the
application by HTTP hostname before looking up the path. The `localhost`
request above still prints `host=localhost` from the default app. On
`alt.localhost`, ask the independent app for `/` instead of `/alt/`:

```bash
curl -fsS --noproxy alt.localhost \
  --cacert server/tls/test_fixtures/alt_cert.pem \
  --resolve alt.localhost:8443:127.0.0.1 https://alt.localhost:8443/
```

This prints `host-router=alt.localhost`. Requesting `/alt/` returns 404
in this mode: the independent app does not inherit routes from the default app.

To verify both modes with curl over HTTP/1.1 and HTTP/2, including that route
boundary, run the isolated local checks with an HTTP/2-enabled curl:

```bash
moon build examples/vhost --target native --release --target-dir _build/vhost_example
python3 -B scripts/load/tls_sni_smoke.py --chains-with-h2
python3 -B scripts/load/tls_sni_smoke.py --host-router-matrix
```

These certificates are shared test fixtures for the local demonstration
only. Use your own certificates and a trusted chain when deploying.

## Verify wildcard precedence over HTTPS

With the same native release build, run
`python3 -B scripts/load/tls_sni_smoke.py --wildcard-matrix` using Node.
A single temporary certificate explicitly covers `books.catalog.localhost`
and `staff.catalog.localhost`. The trusted peer checks both names over
HTTP/1.1 and HTTP/2: books selects the wildcard catalogue app, and staff
selects its exact app. This verifies HTTP routing, not certificate selection
by SNI or wildcard certificate issuance.

## Settings

| Variable | Meaning |
|---|---|
| `VHOST_MODE` | `context`: two certificates and one app. `host-router`: two certificates and separate apps. `default` or unset: one certificate. `wildcard-proof`: one certificate and separate wildcard/exact apps on IPv4 loopback |
| `VHOST_PORT` | bind port (default `8443`; use the same port in the curl commands) |
| `VHOST_HOST` | bind address (default `127.0.0.1`) |
| `VHOST_CERT` / `VHOST_KEY` | the default certificate and key |
| `VHOST_ALT_CERT` / `VHOST_ALT_KEY` | the second certificate and key, used in `context` and `host-router` modes |
| `VHOST_ALT_HOST` | the name of the second host (default `alt.localhost`) |
