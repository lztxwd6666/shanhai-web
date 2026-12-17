# h3

HTTP/3 over QUIC, served on the same certificate and key as `examples/https`.

## Prerequisites

HTTP/3 needs **libquiche** at run time; the binding is `dlopen`-based, so
nothing is needed at build time. Point `SHANHAI_QUICHE_LIB` at a built
`libquiche.so` (or install it where the system loader finds it):

```bash
export SHANHAI_QUICHE_LIB=/path/to/libquiche.so
```

Without libquiche, the process exits with status 1 and prints:

```console
$ moon run examples/h3 --target native
server error: HTTP/3 requires libquiche (set SHANHAI_QUICHE_LIB or install it)
```

Invalid server settings and UDP bind failures also exit with status 1.

Set `SHANHAI_QUIC_DEBUG=1` to turn on the transport's debug log.

## Run

```bash
moon run examples/h3 --target native
```

The default port is **8085 UDP** (`SHANHAI_PORT` overrides it). The certificate
is `server/tls/test_fixtures/cert.pem`, which is self-signed: clients must skip
verification for this loopback fixture only. Use a trusted chain in production.

The example serves plain text at `/`, JSON at `/users/{id}`, a buffered binary
`POST /echo` (up to 256 KiB), and a two-event `GET /events` SSE response.
The example supplies the replay policy: `Last-Event-ID: 1` selects event 2.
After event 2, a reconnect with `Last-Event-ID: 2` gets a bodyless 204, which
tells [EventSource](https://html.spec.whatwg.org/multipage/server-sent-events.html)
to stop reconnecting. This is specific to the demo's fixed two-event history.

## Verify

`curl` needs an HTTP/3-enabled build (`curl --version` lists `HTTP3` under
Features); most distro builds do not have it. The portable check uses
**aioquic**, the independent Python QUIC stack:

```bash
python3 -m pip install aioquic
moon build examples/h3 --target native --release --target-dir _build/h3_example
python3 scripts/load/h3_smoke.py
```

The smoke test launches that binary on an ephemeral loopback UDP port and
checks decoded headers, exact response bodies, concurrent progress of SSE
and JSON streams, a 128 KiB echo through an 8 KiB initial stream window
(with and without request trailers), the upload limit, and reconnection.
Missing `SHANHAI_QUICHE_LIB` fails by default. Only
`SHANHAI_H3_ALLOW_SKIP=1` opts into an explicit skip (exit 77).

With a curl that has HTTP/3:

```console
$ curl --http3-only -k https://127.0.0.1:8085/
hello over h3
$ curl --http3-only -k https://127.0.0.1:8085/users/7
{"id":"7","greeting":"welcome over QUIC"}
```
