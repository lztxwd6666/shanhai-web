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
is the checked-in self-signed fixture. For authenticated local verification,
use the smoke test below; it substitutes an isolated CA and SAN-bearing leaf.
Use a trusted chain in production.

The example serves plain text at `/`, JSON at `/users/{id}`, a buffered binary
`POST /echo` (up to 256 KiB), and a two-event `GET /events` SSE response.
The example supplies the replay policy: `Last-Event-ID: 1` selects event 2.
After event 2, a reconnect with `Last-Event-ID: 2` gets a bodyless 204, which
tells [EventSource](https://html.spec.whatwg.org/multipage/server-sent-events.html)
to stop reconnecting. This is specific to the demo's fixed two-event history.

## Verify HTTP/3 discovery from HTTPS

With an existing libquiche and an HTTP/3-enabled curl, run:

```sh
moon build examples/h3 --target native --release --target-dir _build/h3_example --frozen --deny-warn
SHANHAI_QUICHE_LIB=/path/to/libquiche.so python3 -B scripts/load/h3_alt_svc.py
```

The script enables the example's loopback-only `SHANHAI_H3_DISCOVERY_DEMO=1`
mode, serving one origin on TCP and UDP at the same ephemeral port. Curl
verifies the fixture CA and hostname, learns `Alt-Svc` on a normal HTTPS/2
GET, then uses that temporary cache to fetch the same URL over HTTP/3.
It also requests a catalog page answered directly by middleware. Both HTTPS/1.1
and HTTPS/2 advertise exactly once; a fresh curl then fetches the same cached
body over HTTP/3, with no automatically added advertisement. A second catalog
page sets `Alt-Svc: clear` in middleware after its handler returns. On either
TCP protocol, `clear` is the only value. The normal H3-only example is unchanged.

Here curl is the discovering client, not Shanhai's outbound `Client`. This
does not establish client fallback behavior or widen the supported provider range.

### Verify nominated response hop fields

After the same build, run the focused check with an existing libquiche and
HTTP/3-enabled curl:

```sh
SHANHAI_QUICHE_LIB=/path/to/libquiche.so python3 -B scripts/load/h3_alt_svc.py --hop-fields-only
```

One ordinary GET on each of authenticated HTTP/1.1, HTTP/2 and HTTP/3 to the
same loopback origin returns the exact 26-byte representation, the same
end-to-end `X-Demo-Receipt` and length, and one Date field. The discovery fixture
supplies two application-owned hop fields named in separate `Connection`
fields. HTTP/1.1 retains them; HTTP/2 and HTTP/3 omit both nominated fields and
`Connection`. The check requires the actual requested protocol without
fallback. It does not change the H3-only example.

## Verify

`curl` needs an HTTP/3-enabled build (`curl --version` lists `HTTP3` under
Features); most distro builds do not have it. The portable check uses
**aioquic**, the independent Python QUIC stack, and the `openssl` command:

```bash
python3 -m pip install aioquic
moon build examples/h3 --target native --release --target-dir _build/h3_example
python3 scripts/load/h3_smoke.py
```

The smoke test launches that binary on an ephemeral loopback UDP port. It
requires certificate verification with its temporary CA and a `localhost`
DNS SAN while dialing only `127.0.0.1`. It checks decoded headers, exact response bodies, concurrent progress of SSE
and JSON streams, POST-only method discovery on the same session (OPTIONS
204, GET 405 and exactly one `Allow: POST, OPTIONS` on both), a 128 KiB echo
through an 8 KiB initial stream window
(with and without request trailers), the upload limit, and reconnection.
Missing `SHANHAI_QUICHE_LIB` fails by default. Only
`SHANHAI_H3_ALLOW_SKIP=1` opts into an explicit skip (exit 77).

For a focused authenticated check of the text and JSON GET routes and their
observer outcomes, run `python3 -B scripts/load/h3_smoke.py --verified-get-only`.
The client sends both uppercase and lowercase percent escapes for the same
UTF-8 user ID, requires the exact decoded JSON value `Café Nord`, and checks
that both server outcomes record the canonical path.
This also checks the preference example: `GET /preferences/defaults` sends
two separate Set-Cookie fields. The independent client returns those two
non-sensitive preference pairs as separate Cookie fields on
`GET /preferences`, and the application reads both through `Request::cookie`.
Both requests use the same authenticated HTTP/3 connection.
For a focused SSE check, run
`python3 -B scripts/load/h3_smoke.py --verified-sse-only`. On one authenticated
connection, it replays exactly event 2 after cursor 1, requires a normally
terminated, empty 204 after cursor 2, and then verifies that a regular GET
still succeeds. It also requires the corresponding server outcomes.
The demo also serves an embedded `/assets/guide.txt` through the framework's
resource handler. The default smoke checks the exact GET bytes, a single
bounded range and a suffix range with matching If-Range, a full 200 with no
Content-Range when If-Range is stale, and an empty 304 with the same ETag.
The suffix response must contain the exact final six bytes, range, length,
and ETag. All five requests use one authenticated connection, requiring two
completed 206 and two completed 200 asset outcomes plus the 304.
To run only these asset checks, add `--verified-assets-only`.
For HEAD interoperability, run
`python3 -B scripts/load/h3_smoke.py --verified-curl-head-only` with a curl
build that lists `HTTP3`. It requires HTTP/3 with no TCP fallback, verifies
the temporary CA and localhost name, and checks the representation length
and ETag on the bodyless response. This mode does not require aioquic.
To verify a form submission, run
`python3 -B scripts/load/h3_smoke.py --verified-form-only`. The independent
client URL-encodes two selected catalog titles as repeated `item` fields
and posts them to `/catalog/compare`. The route uses `Request::form` and
returns JSON with the two titles in submission order. The check verifies
the exact UTF-8 and punctuation, a single completed 200 response, and the
authenticated QUIC connection.

Run `python3 -B scripts/load/h3_smoke.py --verified-attachment-only` to
check a multipart upload. The independent client uses Python's MIME
serializer to send a title and a small binary attachment. The example's
`Request::multipart` handler previews the exact filename, media type,
title and bytes as JSON without writing the upload to storage. The check
requires one completed POST on the authenticated local HTTP/3 connection.

The temporary CA and private keys are removed when the smoke exits.

To verify certificate replacement across a listener restart, run
`python3 -B scripts/load/h3_restart_certificate.py` after the same release
build. It needs an HTTP/3-enabled curl that reports peer certificates through
`%{certs}`. The check starts the example twice on the same loopback UDP port,
with a different temporary CA and its localhost leaf each time. Each fresh
GET verifies the CA and name, observes the exact expected leaf, and returns
the expected HTTP/3 body. This does not test hot reload or connection
continuity across restart.

### Verify a bookmarkable comparison receipt

After the same release build, run
`python3 -B scripts/load/h3_comparison_receipt.py` with HTTP/3-enabled curl
and `SHANHAI_QUICHE_LIB` set. A single form POST to
`/catalog/comparison-receipt` returns an empty 303 with a local result URL.
The checker reads the Location, verifies both ordered titles (including UTF-8
and punctuation), and makes two explicit GET requests to that URL. Both
return the same JSON without replaying the form. It requires HTTP/3 with a
trusted temporary CA and verified localhost name on all three requests,
and checks the exact server method, path, and status outcomes. The receipt
uses query parameters, not stored submissions; do not put private data in
these URLs.


When run with `--verified-sse-only`, the smoke also requests
`/grouped-response`. Two application tasks write short, distinct lines to
one response sink; the independent authenticated peer verifies that the two
complete lines arrive once each, in either order, with the declared length.
This is a normal correctness check, not a timing or throughput measurement.


### Verify that an upload handler reads before FIN

After the same native release build, run
`python3 -B scripts/load/h3_upload_prefix.py` with the installed independent
aioquic client and `SHANHAI_QUICHE_LIB` set. The fixture enables a local proof
route, sends only the first six bytes of a known-length form, and waits for
the handler's fixed observation before sending the remaining bytes and a
normal trailer block with FIN.
The check repeats without Content-Length, using the last DATA frame with FIN
instead of trailers. Both forms must return the exact UTF-8 JSON receipt and
one completed HTTP/3 POST outcome.
The streaming multipart preview releases a complete title part first and
checks the handler parsed it before sending the attachment bytes and FIN.
Its response reports the exact UTF-8 title, filename, media type, and bytes
without storing a file.
A separate form sends an explicit skip-import decision first. The standard peer
automatically stops sending the optional title when the server stops the
request direction. It still gets the complete success receipt, then verifies a
normal GET on the same connection. These are ordinary loopback checks, not
claims about other upload shapes, failure behavior, or throughput.


### Verify exact-host and wildcard application routing

After the native release build, run
`python3 -B scripts/load/h3_host_routes.py` with aioquic and
`SHANHAI_QUICHE_LIB` set. One disposable certificate lists each DNS name
explicitly. The peer verifies each name on its own connection and checks
the selected app for a buffered GET and a streaming POST. In particular,
`books.catalog.localhost` selects the `*.catalog.localhost` application, but
the exact `staff.catalog.localhost` application takes precedence for staff.
This is application routing on one UDP listener, not SNI certificate
selection, certificate wildcard issuance, or authorization.

### Verify the streamed host body cap

With the same local provider and independent aioquic client, run:

```sh
SHANHAI_QUICHE_LIB=/path/to/libquiche.so python3 -B scripts/load/h3_host_routes.py --body-limit
```

The authenticated wildcard catalog app at `books.catalog.localhost` has
a 64-byte streamed upload cap. On one connection, the peer sends an
ordinary 64-byte catalog note successfully, then the 65-byte version with
the final period. The latter is rejected with 413 and no receipt; a final
GET confirms that the selected host still has just one accepted receipt.
The request observer must record three completed 200s and one
`body_too_large` 413. This check sends complete declared-length requests,
not early Expect/Continue rejections.

### Verify a streamed URL-encoded form

With the same local libquiche and aioquic dependencies used by the other
HTTP/3 checks, build the example and run the focused verifier:

```sh
moon build examples/h3 --target native --release --frozen --deny-warn \
  --target-dir _build/h3_example
SHANHAI_QUICHE_LIB=/path/to/libquiche.so python3 -B scripts/load/h3_streamed_form.py
```

The independent aioquic client authenticates the disposable loopback server
and sends two ordinary comparison forms. Each sends two HTTP/3 DATA frames
split inside a UTF-8 percent escape, with FIN on the second frame. One
request declares its exact `Content-Length`; the other omits it. Both return
the same ordered titles and numeric item count. The handler uses
`Request::form_stream(limit=512L)` to decode the complete bounded form, not
an incremental or zero-copy field parser.

### Verify an upload waiting for HTTP/3 100 Continue

With the same build, run
`python3 -B scripts/load/h3_streamed_form.py --expect-continue`. The trusted
aioquic peer sends an upload head, waits for a separate 100, and only then
sends DATA and FIN. It checks a streamed form with and without Content-Length
and a buffered echo with a declared length, requiring the exact final 200s.
Libquiche 0.30.1 supplies the optional additional-headers API and the
HEADERS more-frames hint used for uploads without a declared length. The
listener does not require these APIs at startup.

### Verify the combined HTTPS and HTTP/3 listener

The Alt-Svc checker uses `server.run_https_with_h3` with port 0; it waits
for the selected port after both sockets bind. An independent curl process
learns Alt-Svc over verified HTTPS/2, and a fresh process uses that cache to
reach the same URL over HTTP/3 without an HTTP/3 flag.

After the same release build, run
`python3 -B scripts/load/https_h3_drain.py` with Node, aioquic 1.9.3, and
`SHANHAI_QUICHE_LIB` set. Node and aioquic each dispatch one authenticated
report on the shared port. The fixture sends SIGTERM, observes both GOAWAYs,
then releases the reports. Both exact 200 responses finish; the H2 report
produced after drain begins has no automatically added Alt-Svc. The peer sessions
close normally and both sockets are available after bounded listener exit.

### Verify combined host routing

With the same release build and provider configuration, run
`python3 -B scripts/load/https_h3_drain.py --hosts`. The example uses
`server.run_host_https_with_h3` with one disposable trusted certificate
covering the four fixture names. Independent Node HTTPS/1.1 and HTTP/2
clients and aioquic HTTP/3 observe the same default, alternate, wildcard,
and exact-over-wildcard application choices on one actual port. The TCP
responses advertise that port except where the selected app explicitly
sets `Alt-Svc: clear`; HTTP/3 does not add an advertisement. Then an
admitted exact-host H2 report and wildcard H3 report each complete after
their GOAWAY, with different exact response bodies and both sockets freed
after bounded exit.

### Check the managed pair without binding

Use the same combined example executable and settings, with
`--check-config`. This prepares both native contexts and closes them before
returning. Output shows the actual provider versions when discoverable and
whether HTTP/2 was requested and configured. The check opens no TCP or UDP
listener, reports no readiness, and does not try a client handshake.

From the repository root, after the native release build, run
`python3 -B scripts/load/https_h3_preflight.py` with Node, aioquic, and
`SHANHAI_QUICHE_LIB` set. The script reserves one disposable TCP/UDP port
pair while checking the host-routed configuration. After it releases both
reservations, it starts the same binary and configuration and verifies a
trusted HTTPS/2 and HTTP/3 exchange.

### Verify managed certificate rotation

After the same release build, run `python3 -B scripts/load/https_h3_rotate.py`
with Node, aioquic, and `SHANHAI_QUICHE_LIB`. On one owned IPv4 port, Node
and aioquic verify certificate A and each complete a request. The fixture
publishes a second immutable PEM pair for the same DNS name and CA. Fresh
HTTPS/2 and HTTP/3 sessions verify and match the exact certificate B DER;
both retained sessions still have A and complete a second request without
reconnecting. The peers close normally and both transports release the port
after bounded shutdown. The private fixture trigger is a local marker,
not an HTTP management route.

### Verify graceful HTTP/3 shutdown

After the native release build, run
`python3 -B scripts/load/h3_graceful_drain.py` with aioquic 1.9.3 and
`SHANHAI_QUICHE_LIB` set to a provider exposing HTTP/3 GOAWAY. The checker
opens two ordinary request stream IDs on one authenticated connection. It
sends stream 4's HEADERS first, waits for dispatch, and sends SIGTERM to the
owned process. After the client parses exclusive GOAWAY cutoff 8, it
delivers the already opened stream 0's HEADERS, then releases both report
handlers. Both return the exact 200 body and FIN. The checker closes the
peer normally and checks the process exits and releases its UDP port. It
does not allocate another request stream after shutdown starts or measure
packet loss or deadline behavior.

### Verify buffered request trailers

After the same native release build, run `python3 -B scripts/load/request_trailers.py`
with Node, aioquic, and `SHANHAI_QUICHE_LIB` set. On the owned combined
listener, Node sends a chunked HTTPS/1.1 request and an HTTPS/2 request with
terminal HEADERS; aioquic sends DATA then trailing HEADERS with FIN.
The report handler echoes the exact buffered rows and reads the declared
`x-report-rows: 2` only through the completion snapshot, never through
the initial request headers.

### Verify streamed response trailers

On an owned IPv4 loopback, build the native example with
`moon build examples/h3 --target native --release --target-dir _build/h3_example --frozen --deny-warn`.
With `SHANHAI_QUICHE_LIB` pointing to a provider with the additional-headers
entry point and an environment with Node.js and aioquic, run
`python3 -B scripts/load/response_trailers.py` from the repository root.
The script runs the paired listener on a disposable port and verifies one
`GET /report` per transport with a checked fixture CA: both body rows
arrive before the terminal `x-report-rows: 2` field, which is not part of
the initial head. Node uses HTTPS/1.1 chunked trailers and HTTP/2 trailing
HEADERS; aioquic checks HTTP/3 trailing HEADERS with FIN.

For each of those three requests the same fixture checks one opt-in local
write event and one legacy request observation. Those local events are not
peer acknowledgements; the independent clients separately check delivery.
