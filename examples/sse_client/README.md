# Consume one SSE response

Run the independent loopback example and interoperability check from the repository root:

```sh
python3 -B client/interop/sse_once_smoke.py
```

The fixture serves a chunked HTTP/1.1 stream on a temporary loopback port. The
example prints `done` and `cursor: next` after the complete response. The
peer begins a second event with ID `future` but ends the HTTP body before
the event's blank line. The example neither prints that event nor advances
the cursor to its ID. The check passes that printed ID to a second invocation, verifies exactly
`Last-Event-ID: next` on the same URL, and observes the resumed event and
new cursor.
The peer sends a declared `X-Batch` HTTP trailer and waits for the client
to close first, verifying completion without waiting for peer socket EOF. The check
also verifies that a callback can stop an open stream before the server sends
the final HTTP chunk. It passes an observed cursor into a second finite
request and confirms that an ID ending with a space is returned intact but
rejected for HTTP resume before dialing. A separate three-request case
replays the exact UTF-8 ID after the leading BOM, a multibyte ID character,
and the event-ending CRLF cross HTTP chunk boundaries. An empty ID then
clears the cursor, and the next request omits the header. Neither program
contacts an external service. A distinct fixture sends one 103 Early Hints
head followed by the final stream in the same write; the client delivers
exactly the final event and its cursor and closes after the terminal chunk.
An open subscription delivers its first event, then returns
`ClientError::Timeout` when the configured deadline expires; the peer
observes the client close without reconnecting. A separate finite batch uses
Content-Length instead of chunked coding; the client delivers the inherited
and updated cursor events and closes at the declared byte count while the
peer remains open. An unfinished final block does not replace the committed ID.

With a compatible local server listening on port 8080 and serving `/finite`,
make the first call without a cursor. To resume, pass the ID printed after
`cursor:` as a single argument, without the label:

```sh
moon run examples/sse_client --target native -- 8080
moon run examples/sse_client --target native -- 8080 'next'
```

Each call consumes one response. The example does not reconnect or persist
the cursor, and the server must support `Last-Event-ID` on the same URL.

## Verified HTTPS

The same example accepts an explicit trust file for a local HTTPS endpoint
whose certificate verifies for localhost. Use the unified `Client::consume_sse`
entry for both schemes:

```sh
moon run examples/sse_client --target native -- --tls-ca /path/to/ca.pem 8443
moon run examples/sse_client --target native -- --tls-ca /path/to/ca.pem 8443 next
```

A separate independent Python TLS/HTTP1 fixture creates its own temporary CA,
checks the original localhost SNI, sends an event before terminal framing,
then tests fixed-length and chunked batches and same-URL explicit resume.
The client returns without waiting for TLS or TCP EOF and the peer observes
closure. It also runs two actual example invocations. Run from the checkout root:

```sh
python3 -B client/interop/sse_tls_smoke.py
```

The same HTTPS fixture also exercises `Client::consume_sse_batches`: two
server-defined exclusive checkpoints, an inherited data-only response that
ends without another request, a fresh checkpoint the caller declines, and a confirmed checkpoint where
the caller chooses to stop.
No generic exactly-once or automatic reconnect claim is made.

### Manual UTF-8 resume

The printed cursor is an **update**, not a replacement for your stored
value on every call. If a successful complete response has no `cursor:`
line, keep the preceding ID and pass it again on your next explicit call.
An empty `cursor: ` line clears the ID: omit the cursor argument next time.
An ID-only block can update it without any event data.

The independent Node test uses verified HTTPS/1.1 and HTTP/2-only peers:

```sh
moon build examples/sse_client --target native --frozen --deny-warn
python3 -B client/interop/sse_bearer_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe --manual-resume
```

For each peer the checker runs four separate invocations. The first gets
a UTF-8 cursor (`書架-🍵-é`) and ignores a trailing unfinished ID block.
The next two requests send its exact original UTF-8 header bytes: the
second response has data only (no cursor update) and the third has only
an empty ID (clear). The fourth request omits the header and receives a
fresh event. The peer checks the exact same URL, localhost SNI and one
fresh verified connection per invocation. There is no automatic retry,
reconnect or persistent ID storage.

## Authenticated HTTPS with an explicit resume

The unified SSE method accepts an optional bearer_token for a single direct
verified HTTPS exchange. The token is not stored in the client or copied
into the returned cursor. The CLI accepts SHANHAI_SSE_BEARER from its
environment when using --tls-ca. Do not put a real credential on the
command line, in logs or in a fixture.

Build the native example and run the independent Node HTTPS check with
OpenSSL CLI available:

```sh
moon build examples/sse_client --target native --frozen --deny-warn
python3 -B client/interop/sse_bearer_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe
```

The checker uses a synthetic token and disposable CA. The peer verifies
one authorization field on each call and the exact printed cursor on the
second call to the same URL. The client does not forward credentials to
redirects or proxies, downgrade to HTTP, or reconnect on its own.


Pass `--batches` to the independent checker to run one bounded authenticated
call. The example uses `--tls-batches-ca <ca.pem> <port>`, confirms the
first checkpoint and stops after confirming the second. The peer verifies
two requests to the same URL, one bearer field on each, and the exact
confirmed cursor on the second; there is no third request. This is normal
finite batching, not retrying a partial or failed response, and the example
does not persist checkpoints.

To verify the same API against a verified **HTTP/2-only** TLS peer, use
`--h2-batches` instead:

```sh
python3 -B client/interop/sse_bearer_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe --h2-batches
```

Node accepts only `h2`, checks localhost SNI, one exact synthetic bearer
field per stream, no initial cursor, and the exact caller-confirmed cursor
on the second request to the same URL. It splits each event across DATA
writes and ends each response with END_STREAM, without a Content-Length.
The example prints both receipts and the final confirmed cursor; the peer
sees no third request. The original `--batches` runs the HTTP/1.1 regression.

Use `--h2-terminal` to check a server-directed stop. The same Node peer
sends one finite event and then replies to the resume GET with a 204 whose
HEADERS carry END_STREAM, without DATA or Content-Length. The client
reports `NoProgress`, keeps the confirmed `next` cursor, and opens no
third request.

```sh
python3 -B client/interop/sse_bearer_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe --h2-terminal
```

### Verify that a batch checkpoint can be resumed

Run the authenticated HTTP/2 checker above with `--h2-checkpoint-limit`.
Its first event establishes `next`; the second GET sends that exact cursor.
The independent Node peer then sends a complete catalog event whose
multibyte ID is 8,193 UTF-8 bytes. The example delivers its data, prints
no second checkpoint, and reports `NoProgress` with `next`. The peer sees
two connections, not a retry with an ID the client could not send.

## Bounded automatic reconnect

Use `Client::subscribe_sse` for a direct endpoint that ends responses and
supports resuming by event ID. In contrast to the one-response and
caller-confirmed examples above, this call reopens the same URL after
clean 200 responses, including a heartbeat with no event. A 204 stops it.
Against your own localhost TLS endpoint serving `/finite`:

```sh
moon run examples/sse_client --target native -- --tls-subscribe-ca /path/to/ca.pem 8443 seed
```

The example bounds the call to six fresh connections, 8192 bytes per response,
and five seconds total, with a fixed 25 ms delay between attempts. Use
`--tls-subscribe-hints-ca` instead of `--tls-subscribe-ca` to honor valid
`retry:` lines within a 25–220 ms window. The library default is a fixed
1000 ms, with hints disabled. A network failure is an error, not an instruction
to reconnect. A direct trusted plaintext subscription can also consume a
200 without length or transfer coding; ordinary TCP EOF then completes
HTTP framing, not proof that the peer sent every intended byte. The
stream is not a durable queue; events may repeat.

Reproduce the full exchange against independent Node HTTPS/1.1 and
HTTP/2-only peers with a temporary test CA:

```sh
moon build examples/sse_client --target native --frozen --deny-warn
python3 -B client/interop/sse_bearer_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe --subscribe
```

Each peer runs both the fixed-delay and bounded-hints examples and sees four requests per run: the supplied `seed`, then `next`, `next`
again after a heartbeat, then no cursor after an explicit empty ID. A
trailing unfinished ID is never sent, and no fifth request follows the 204.
The peer sends an oversized decimal hint, an invalid hint and then a zero.
Only the bounded-hints run waits for the capped interval and carries it
across the invalid input; neither run can be forced to wait indefinitely.

To verify direct trusted plaintext HTTP/1.1 against an independent Python
peer that sends close-delimited responses, use:

```sh
moon build examples/sse_client --target native --frozen --deny-warn
python3 -B client/interop/sse_plain_subscription_smoke.py _build/native/debug/build/examples/sse_client/sse_client.exe
```

The peer ends each 200 without a length or transfer coding and checks the
exact same-URL resume sequence (seed, next, next, omitted), followed by
a terminal 204. Run the same example against a trusted local endpoint
with `moon run examples/sse_client --target native -- --subscribe 8080 seed`.

To check a graceful retirement before HTTP/2 admits the first GET, use
`--subscribe-drain` instead of `--subscribe` in the command above.
The Node peer starts at zero stream capacity and observes the actual SETTINGS
acknowledgement before granting one stream or retiring without a request.
The subscription replaces at most one such connection: three connections can
yield two responses, and the six-connection cap can yield five. A second
unadmitted retirement, or a reset after a GET, raises without another dial.
Neither the single-response nor caller-confirmed batch API replaces a connection.
