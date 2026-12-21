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

The binding is verified end to end against `curl`, independent Python TLS clients, and the Ubuntu 22.04/24.04 CI provider matrix (TLS 1.2/1.3, ALPN h2, mTLS, SNI, lifecycle).

## Check the OpenSSL library in the runtime image

A build without OpenSSL headers does not prove the runtime can load the
provider. On Linux the adapter tries `libssl.so.3`, `libssl.so.1.1`, then
`libssl.so`. It checks required symbols on the first library that opens; an
ABI failure does not fall back to the next candidate. These are loader
names, not a supported release range.

At startup, `server.run_tls` reports:

- No candidate opened: `OpenSSL is not available on this host`.
- A candidate opened but lacks a required symbol:
  `OpenSSL was found but is missing a required TLS adapter symbol`.

Before opening a listener, a deployment can check the selected library and
record its release in the same process (let the error abort startup):

```moonbit nocheck
///|
fn check_tls_runtime() -> Unit raise @tls.TlsError {
  @tls.check_provider_policy()
  println(@tls.library_version().unwrap_or("OpenSSL release unavailable"))
}
```

The policy check creates a temporary server context with no credentials and
opens no connection. The release string comes from the loaded library, not
the `openssl` command or a negotiated TLS version.

From the repository root, these focused native tests open no listener:

```sh
moon test --target native server/tls/library_version_test.mbt
moon test --target native server/tls/provider_policy_test.mbt
moon test --target native server/tls/provider_client_verify_test.mbt
```

A separate offline harness compiled the unmodified adapter and exercised
context setup on the following Linux x86-64 providers:

| Loaded release | How selected for the observation | Context checks |
|---|---|---|
| OpenSSL 3.5.10 | Normal loader selection via `libssl.so.3` | All passed |
| OpenSSL 1.1.1w | Harness isolated the installed `libssl.so.1.1` and its matching `libcrypto.so.1.1` in a fresh process | All passed |

The checks were required symbol loading, default provider policy, the
repository's matching PEM pair, TLS 1.2 minimum on the resulting context,
HTTP/2 ALPN callback installation, and readback of both required-client-
certificate verification bits. The isolated second observation does not
change Shanhai's usual provider selection.

This is not a supported release range, an endorsement of either deployment,
a provenance check, or proof that TLS, ALPN, or mutual TLS can complete on
the wire. Run the focused tests in the deployment image and separately
verify the actual protocols and policies you enable.

## Live certificate reload

`Context::reload(cert_path, key_path)` builds a fresh server context and
validates its certificate/key pair, policy, ALPN and client-certificate
settings, and every registered SNI host certificate before atomically swapping
the active handle. A validation failure leaves the previous context serving
unchanged and raises `BadCredentials`/`Protocol` without disturbing the
listener. New connections use the replacement; established connections keep
their negotiated state. Old contexts are retained until `Context::close()`, so
in-flight handshakes and connections are not invalidated.

Callers own the files: use atomic replacement (`rename`) and restrict write
access to the certificate directory. `Context::reload` reads the same paths
passed to `Context::new`/`Context::add_host`; SNI children are rebuilt from
the host tuples saved by `add_host`. The HTTPS example exposes this through
`SHANHAI_TLS_RELOAD_MS`; see its README and `scripts/load/tls_verified_loopback.py --live-reload`.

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


## Certificate chains and ALPN

Both the default context and each SNI host take a PEM certificate file with
the leaf first, followed by its intermediates in issuer order. A client that
trusts the root should not have to install the intermediates separately.
See [RFC 8446 §4.4.2](https://www.rfc-editor.org/rfc/rfc8446#section-4.4.2)
and [OpenSSL's chain loader](https://docs.openssl.org/3.0/man3/SSL_CTX_use_certificate/).

With `ctx.enable_h2()`, the server prefers `h2`, then `http/1.1`. A client
that omits ALPN can still use HTTP/1.1. If it offers ALPN but no supported
protocol, OpenSSL sends `no_application_protocol` as required by
[RFC 7301 §3.2](https://www.rfc-editor.org/rfc/rfc7301#section-3.2).

Verify both default and SNI chains with a temporary test CA, plus ALPN
selection, fallback and mismatch, from the repository root:

```sh
moon build examples/vhost --target native --release --target-dir _build/vhost_example
python3 scripts/load/tls_sni_smoke.py
```

Add `--chains-only` to verify just the two HTTPS responses with distinct
intermediates and a client that trusts only their shared root. With an installed
HTTP/2-enabled curl, use `--chains-with-h2` to also verify HTTP/1.1 and HTTP/2
200 responses and matching bodies for both names on the same loopback
listener. The opt-in mode verifies the fixture CA and DNS names and does not
count HTTP/1.1 fallback as HTTP/2. This checks TLS/SNI and the example, not
HostRouter behavior or a supported OpenSSL release range.

With Node.js installed, run `python3 scripts/load/tls_sni_smoke.py --h2-preference`
to verify server preference independently of client order. For both the
default and alternate SNI names, Node verifies the temporary CA and DNS name,
offers `http/1.1` before `h2`, and requires negotiated `h2` and the exact HTTP/2
200 body. This is a local interop check, not a provider certification.

For per-request HTTPS host routing, pass a `@web.HostRouter` to
`@server.run_host_tls_with_context`. It validates registered apps before
binding, then selects the app from HTTP/1 Host or HTTP/2 authority. SNI and
certificate selection remain independent on the caller-owned TLS context.
The vhost smoke script's `--host-router-matrix` exercises both protocols
and distinct application responses. This entry point does not handle HTTP/3.

`require_client_cert(ca_file=...)` applies to the default and SNI contexts.
Each child keeps its own reference to the parent's
[OpenSSL trust store](https://docs.openssl.org/3.0/man3/SSL_CTX_set_cert_store/),
so the CA can be configured before or after registering hosts. Verify with
both a CA-signed client and an anonymous client on the same virtual host:

```sh
moon build examples/https --target native --release --target-dir _build/https_example
SHANHAI_HTTPS_BIN=_build/https_example/native/release/build/examples/https/https.exe \
  python3 scripts/load/tls_sni_mtls.py
python3 scripts/load/tls_close_notify.py
```
