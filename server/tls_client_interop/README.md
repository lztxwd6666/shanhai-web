# Verified client TLS provider feasibility

Run `python3 server/tls_client_interop/memory_bio_smoke.py` explicitly on a
machine with Python's OpenSSL-backed SSL module, OpenSSL CLI, and Node on PATH.
It generates a short-lived private test CA and localhost DNS-SAN certificate
in a temporary directory, connects to one disposable IPv4 loopback TLS peer,
and removes the fixtures on exit.

The smoke checks local OpenSSL provider symbols and uses a client memory BIO
to verify chain trust, the localhost name, and selected ALPN `h2`. It also
checks that ciphertext is still pending when the local TLS 1.3 handshake
reports completion and that flushing it lets the independent peer finish.
The default mode does not run Shanhai's client or exchange HTTP/2 application
bytes. It does not prove that these symbols exist on other providers.

Run the same script with `--shanhai` for the actual opt-in native client method. It
starts Node's independent HTTP/2 TLS peer and runs a Shanhai client test over one owned IPv4 loopback socket. The fixture requires a
private test CA, DNS SAN and SNI for localhost, exact h2 ALPN, and a final
flight on the TLS 1.3 Done transition. The peer checks the HTTPS request,
returns a body, and observes connection close. Add `--post` to check the
JSON body and headers on Node and require HTTP 201 in the client. Add `--proxy`
to connect via Node's HTTP/1 CONNECT handler, fixed to that fixture's own
loopback TLS endpoint. The client still verifies the origin hostname. The test calls `Client::send_https2_once` directly.

Add `--default-roots` to test OpenSSL's default-root loader without supplying
an explicit CA to Shanhai. Only the test subprocess sees `SSL_CERT_FILE` set
to the temporary root and `SSL_CERT_DIR` set to an empty directory. This verifies
the default-loading path, not a Linux distribution's installed trust bundle.

## Proposed native verified-client boundary

- Give the native client its own OpenSSL context and connect-state handle. Keep
  existing server contexts and the default Client transport unchanged. Load
  the client-only provider symbols separately and fail closed when missing.
- Require the caller's origin hostname and trust policy independently of
  the chosen numeric socket peer. Load system roots or an explicit CA file,
  enable peer verification, and configure OpenSSL hostname verification
  before the first handshake step. Send the DNS hostname in SNI. A first
  slice can reject IP origins rather than applying DNS-name rules to them.
- Offer only `h2`. Require successful certificate verification and the exact
  ALPN token from the same TLS handle before delivering a plaintext channel.
  No missing-ALPN fallback, redirect, or automatic retry.
- Start the memory-BIO handshake by stepping and draining ClientHello before
  waiting for a read. Drain output on WANT_READ, WANT_WRITE, and success;
  flush the final flight before exposing any application callback. Preserve
  ciphertext already read into the BIO and drain post-handshake output before
  awaiting more ciphertext.
- Use one cooperative deadline across connection setup, handshake and
  exchange. Transfer ownership only after verification and final flush;
  failures and cancellation close the TLS handle and socket exactly once.
- Reuse a private HTTP/2 driver over that verified channel with an HTTPS
  request scheme. Do not relax the public cleartext callbacks' scheme guard.
  Before claiming HTTPS HTTP/2 support, verify a real response using this
  actual Shanhai path against an independent loopback h2 TLS peer.
