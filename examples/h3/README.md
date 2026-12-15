# h3

HTTP/3 over QUIC, served on the same certificate and key as `examples/https`.

## Prerequisites

HTTP/3 needs **libquiche** at run time; the binding is `dlopen`-based, so
nothing is needed at build time. Point `SHANHAI_QUICHE_LIB` at a built
`libquiche.so` (or install it where the system loader finds it):

```bash
export SHANHAI_QUICHE_LIB=/path/to/libquiche.so
```

Without it the process exits with:

```console
$ moon run examples/h3 --target native
server error: HTTP/3 requires libquiche (set SHANHAI_QUICHE_LIB or install it)
```

Set `SHANHAI_QUIC_DEBUG=1` to turn on the transport's debug log.

## Run

```bash
moon run examples/h3 --target native
```

The default port is **8085 UDP** (`SHANHAI_PORT` overrides it). The certificate
is `server/tls/test_fixtures/cert.pem`, which is self-signed: clients must skip
verification, which is what the check below does.

## Verify

`curl` needs an HTTP/3-enabled build (`curl --version` lists `HTTP3` under
Features); most distro builds do not have it. The portable check uses
**aioquic**, the independent Python QUIC stack:

```bash
python3 -m pip install aioquic
python3 scripts/load/h3_smoke.py
```

`h3_smoke.py` builds `examples/h3`, makes a plain and a JSON request over QUIC,
and asserts the bodies. It skips (exit 0) when `SHANHAI_QUICHE_LIB` is unset.

With a curl that has HTTP/3:

```console
$ curl --http3-only -k https://127.0.0.1:8085/
hello over h3
$ curl --http3-only -k https://127.0.0.1:8085/users/7
{"id":"7","greeting":"welcome over QUIC"}
```
