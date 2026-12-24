# middleware

A service with access logging, CORS, compression, signed sessions, and metrics.

## Run

From the repository root:

```sh
moon run examples/middleware --target native
```

## Verify compression

In another terminal, send these two requests in order:

```sh
curl -fsSi -H 'Accept-Encoding: gzip' http://127.0.0.1:8081/
curl -fsSi --compressed -H 'Accept-Encoding: gzip' http://127.0.0.1:8081/metrics
```

The greeting is smaller than the default 512-byte threshold, so it has no
`Content-Encoding` header. After that request has been recorded, the metrics
response is large enough to compress. It shows `Content-Encoding: gzip` and
contains metrics such as `shanhai_requests_total`. Curl's `--compressed`
option decodes the body for display without hiding the wire encoding header.

### Repeatable wire check

```sh
moon build examples/middleware --target native --frozen --deny-warn
python3 -B examples/middleware/check_compression.py \
  _build/native/debug/build/examples/middleware/middleware.exe
```

The standard-library client starts the demo on an ephemeral IPv4 loopback
port and fetches its fixed `/catalog` representation with `identity` and
`gzip`. It verifies the exact text bytes (decompressing the gzip body
independently), a single matching Content-Length, and Vary in both cases.
The example's strong ETag is retained for identity and weakened for the gzip
representation. The same independent peer then presents each representation's
validator in conditional GET and HEAD; both return a bodyless 304 with the
same tag and `Vary: Accept-Encoding`.

The catalog opts into revalidation in a layer registered **before** compression
(the first `wrap` runs last on the response). Revalidating inside the route
would produce a 304 before compression could select and label the encoded
representation. The example applies this policy only to `/catalog` and does
not generate validators or change cache policy. This ordering still renders
and, for gzip, encodes the representation before comparing its tag.

## Verify the CORS exchange

```sh
python3 -B examples/middleware/check_compression.py --cors \
  _build/native/debug/build/examples/middleware/middleware.exe
```

The loopback check sends an ordinary preflight for a catalog GET with a custom
header, then sends that GET. It checks the demo's permissive response headers,
no credential grant, and the exact catalog text. The catalog group and app
use the same permissive policy: the GET has just one
`Access-Control-Allow-Origin: *`, not two fields that a browser would combine
into an invalid grant. A GET without Origin still
returns `Vary: Origin` but does not grant cross-origin access. The test Origin
is only a request header; all exchanges go to the local demo.

## Verify completed-response metrics

```sh
python3 -B examples/middleware/check_compression.py --wire-metrics \
  _build/native/debug/build/examples/middleware/middleware.exe
```

On one local connection, the check sends a greeting GET (200), an unmatched
GET (404), then scrapes `/metrics`. The scrape shows one completed response
in each status class under `shanhai_wire_requests_total`, alongside the
separate dispatch counters in `shanhai_requests_total`. It does not yet count
the scrape itself. Do not add the two families: an ordinary GET appears in both.

## Inspect other responses

The example's terminal shows access logs. You can also inspect the CORS headers
or fetch metrics without requesting compression:

```sh
curl -i -H 'Origin: https://example.com' http://127.0.0.1:8081/
curl -fsS http://127.0.0.1:8081/metrics
```

The same check fetches a buffered embedded document with identity and gzip
encoding. Identity advertises byte ranges and handles an ordinary prefix
request with 206 and exact `Content-Range`; the newly encoded gzip 200 does
not advertise the identity document's range offsets.
