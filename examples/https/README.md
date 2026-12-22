# https

The same service served over TLS. Certificates are the test fixtures shipped
with `server/tls`; replace them with your own before deploying.

```
moon run examples/https --target native
curl -k https://127.0.0.1:8443/
curl -k https://127.0.0.1:8443/health
```

To reproduce a verified mutual-TLS HTTP/2 exchange on Linux, build the example
and run the owned-loopback fixture with an HTTP/2-enabled curl:

```sh
moon build --target native examples/https
python3 -B scripts/load/tls_verified_loopback.py --mtls --full-h2
```

The fixture creates short-lived test certificates, verifies the CA and DNS
name, and checks the negotiated HTTP version and response body. It does not
disable verification, accept HTTP/1.1 fallback, or establish a provider range.

To verify certificate replacement after a process restart, rerun the fixture
with `--restart-cert`. It checks the new leaf on the same loopback address
and port after the old listener has stopped. This is not a hot-reload test.

Run `python3 -B scripts/load/tls_verified_loopback.py --tls12 --full-h2`
to verify HTTP/2 with TLS 1.2 and TLS 1.3 separately. Curl pins each exchange
to the selected TLS version and checks the fixture CA, DNS name, exact
HTTP/2 version, status, and body without accepting fallback.

Run `python3 -B scripts/load/tls_verified_loopback.py --provider-only` to
observe the OpenSSL release reported by this serving process. The fixture
cross-checks the mapped Linux library and verifies a normal HTTPS GET and
clean close separately under TLS 1.2 and TLS 1.3. For the example's startup
diagnostic alone, set `SHANHAI_TLS_REPORT_PROVIDER=1`. It reports the loaded
release, not the negotiated TLS version or a supported range.


For live certificate replacement without restarting the listener, set
`SHANHAI_TLS_RELOAD_MS` to a positive polling interval in milliseconds. The
example watches the default certificate and key and the optional SNI
certificate and key configured with `SHANHAI_SNI_*`. Updating either pair
triggers `@tls.Context::reload`, which validates the full configuration and keeps the
previous certificates when validation fails. Only new connections observe the
replacement; established connections keep their negotiated state, and old
contexts are retained until `ctx.close()`.

After a successful reload, the example can also log
`TLS certificate reload scope: default`, `alternate`, or `both`, based on
which watched certificate/key pairs changed since its previous applied
snapshot. It omits the scope if it cannot attribute the change to a stable
snapshot. The diagnostic does not print paths or credentials.

Run `python3 -B scripts/load/tls_reload_h2_session.py --both` after building
the native example to verify one paired rotation. The disposable fixture
publishes both complete pairs with a single directory-pointer replacement.
An independent Node client verifies that existing mTLS HTTP/2 sessions for
both DNS names still serve requests with their previous leaves, while fresh
sessions serve requests with the new leaves. The example reports scope
`both`. This is not a guarantee for separate updates to individual files.

Run `python3 -B scripts/load/tls_verified_loopback.py --live-reload` to verify
SNI-only rotation without changing the default leaf, successful default
replacement, rejection of an invalid file while the old leaf keeps
serving, and recovery on a later valid file within one listener process. Add
`--mtls` to repeat the rotation with a listener requiring a client certificate
and a trusted client making the HTTP/1.1 requests. Also add `--reload-h2` to
verify fresh mTLS HTTP/2 requests to both names before and after rotation,
with curl pinning the configured key on each connection.

For an established mTLS HTTP/2 session, run
`python3 -B scripts/load/tls_reload_h2_session.py` from the checkout after
building the example. The independent Node client sends one GET before
rotation and one after it on the same verified TLS socket. That session
retains the original certificate; a fresh verified session serves the
replacement. Use `--sni-tls12` to rotate only the alternate certificate on
owned loopback: the old authenticated HTTP/2 session keeps its leaf, a new
alternate session receives the replacement, and a new default session keeps
the unchanged default leaf. The verifier confirms TLS 1.2 on all three.

For graceful shutdown while a request is in flight, run
`python3 -B scripts/load/tls_reload_h2_session.py --shutdown-active`.
The fixture waits for the server to dispatch one GET, sends SIGTERM, and
releases the handler only after Node observes GOAWAY(NO_ERROR) covering that
stream. The original authenticated HTTP/2 session must deliver the exact
200 response and end the stream. The barrier route is enabled only for this
fixture; it is not part of the example's default routes.

### Non-binding configuration preflight

Run the built HTTPS example with `--check-config` in the same working
directory and with the same environment you use to serve. It initializes
the configured TLS context (including enabled ALPN, SNI and client
verification) then exits before binding or starting certificate reload.
Success prints the provider release and configured capability flags, not
certificate paths or host names. Configuration setup failures return nonzero.
This does not verify a peer handshake or guarantee that the port is free.

Run `python3 -B scripts/load/tls_reload_h2_session.py --preflight` after
building the example to verify the no-bind behavior and the same configured
mTLS/SNI setup over actual independent HTTP/1.1 and HTTP/2 loopback requests.
