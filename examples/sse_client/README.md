# Consume one SSE response

Run the independent loopback example and interoperability check from the repository root:

```sh
python3 -B client/interop/sse_once_smoke.py
```

The fixture serves a chunked HTTP/1.1 stream on a temporary loopback port. The
example prints `done` and `cursor: next` after the complete response. The check
also verifies that a callback can stop an open stream before the server sends
the final HTTP chunk. It passes an observed cursor into a second finite
request and confirms that an ID ending with a space is returned intact but
rejected for HTTP resume before dialing. Neither program contacts an
external service.

To use the example with a compatible local server listening on port 8080 and
serving `/finite`, run `moon run examples/sse_client --target native -- 8080`.
This example does not reconnect or persist the cursor.
