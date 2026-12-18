# HTTPS GET and POST with the default Client

This program calls `Client::send`, not an HTTP/2 opt-in. Use a TLS endpoint you
control and pass a CA PEM when its certificate uses your local test root.

```sh
moon run examples/alpn_client --target native -- https://localhost:8443/catalog ./root.pem
```

To reproduce with independent disposable loopback peers and ephemeral certs,
run the commands below from the repository root:

```sh
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --origin --asset credit
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --origin --redirect head --default-client --accept
```

The HTTP/1.1 fixture checks two requests on one verified TLS session. The
HTTP/2 fixtures check the full 2,200,000-byte body and the default HEAD-to-GET
rewrite after 303, including a same-origin response cookie. This is a
buffered client, not a multiplexing or streaming example. The custom CA
examples above intentionally use fresh HTTP/2 connections. To check
same-session GET and HEAD with isolated default system roots on loopback:

```sh
python3 -B client/interop/h2_sequential_smoke.py
```

This verifies client streams 1 and 3 on one TLS session, then verifies
fresh connections for custom trust and a shorter configured deadline.

Two additional ordinary interoperability modes are available:
`--shanhai --alpn http/1.1 --tls12 --alternate-loopback --common-name`
uses a TLS 1.2 HTTP/1.1 peer on the second address of dual-stack localhost;
`--shanhai --alpn http/1.1 --raw-eof` checks a close-delimited HTTP/1.1
response on a peer that closes TCP without TLS close_notify.


For a JSON POST to an endpoint you control, append `post` after the CA path.
The example sends `{"book":7}` with Content-Type and Accept. The owned test
suite verifies the exact payload and a 201 on both protocols:

```sh
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1 --post --default-client --accept
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --origin --post --default-client --accept
```

For a GET through a proxy you control, pass a validated plain HTTP CONNECT
proxy address. This form still calls `Client::send` and sends the request
only inside the verified TLS tunnel:

```sh
moon run examples/alpn_client --target native -- https://localhost/catalog ./root.pem proxy=http://127.0.0.1:3128
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --proxy --default-client --accept
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1 --proxy --default-client
```

The configured proxy supports eligible HTTPS GET, HEAD, and bounded buffered POST. It does not
make direct requests, pool tunnels, forward credentials to the proxy, or
follow redirects to another origin.

To send the example JSON through the proxy, put `post` before `proxy=`.
The retained loopback fixture also verifies an exact 20 KiB upload on both
protocols and a closed HTTP/1.1 response that does not trigger a POST retry:

```sh
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --proxy --post --default-client --large-post --accept
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1 --proxy --post --default-client --large-post --accept
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1 --proxy --post --default-client --large-post --accept --close-post
```

For plain HTTP through a trusted forward proxy you control, use `forward=`
instead of the CA and CONNECT options. Append `head` for HEAD:

```sh
moon run examples/alpn_client --target native -- http://catalog.example.test/books forward=http://127.0.0.1:3128
moon run examples/alpn_client --target native -- http://catalog.example.test/books forward=http://127.0.0.1:3128 head
python3 -B client/interop/forward_smoke.py
```

This configuration sends only headerless, bodyless GET/HEAD. The loopback
smoke checks the exact target and Host, bounded chunked response, bodyless
HEAD, same-origin redirect, and no retry after an ordinary failed exchange.
There is no cookie jar participation, authentication, pooling, streaming,
cross-origin redirect, or direct fallback.
