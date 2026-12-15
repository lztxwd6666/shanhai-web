# Testing a Shanhai application

Start with in-process tests for routes, middleware, authorization, and response
shapes, then add real transport tests for the parts that depend on the wire.

## In-process requests

A fixture runs the real application router and middleware without opening a
socket. In a module that already depends on Shanhai, create a non-executable
package named `widget_tests` with this `widget_tests/moon.pkg`:

```text
supported_targets = "-all+native"

import {
  "moonbitlang/core/async",
  "moonbitlang/core/json",
  "shanhai/shanhai/http",
  "shanhai/shanhai/testkit",
  "shanhai/shanhai/web",
} for "test"
```

The test runner needs `moonbitlang/core/async` for `async test`, even when
the test never calls `@async` itself. Save the example as
`widget_tests/widgets_test.mbt`:

```moonbit
async test "a new widget returns JSON" {
  let app = @web.App::new().post("/widgets", req => {
    let count : Int32 = req.json()
    @web.Response::json(count + 1).status(201)
  })
  let response = @testkit.TestRequest::new(@http.Post, "/widgets")
    .with_json(@json.parse("4"))
    .send(app)
  assert_eq(response.status(), 201)
  assert_eq(response.header("content-type"), Some("application/json"))
  assert_eq(response.json(), @json.parse("5"))
}
```

Run it from the module directory:

```sh
moon test widget_tests --target native --deny-warn
```

Use `with_header` to replace a field, or `with_header_line` to send a repeated
field. Set `Host` yourself when a route or middleware uses it. `header_values`
returns separate response fields, including individual `Set-Cookie` lines.
`text()` and `json()` reject invalid input instead of silently replacing it.

`send` defaults to a five-second async deadline and a 1 MiB response capture
limit. Raise either deliberately for a test that needs it. A finite streamed
body is collected in order, and a declared stream length must match the bytes
produced. HEAD and bodyless statuses do not run the producer. The deadline can
cancel cooperative async work; it does not preempt synchronous CPU work.

For a HEAD fixture, `response.content_length()` reports the representation
length the application supplied, even though `response.body()` is empty. It
returns `None` for an unsized stream and does not synthesize a Content-Length
header.

The generated Tasks project uses the same API against an in-memory SQLite
database. Run `moon test cmd/main --target native` from a generated project.

### Build query fixtures from decoded values

Use `with_query_param(name, value)` when your test starts with decoded query
data. Pass the literal value, not a percent-encoded string. For example,
writing `category=A+B` directly in a raw target decodes as `A B`, whereas
`with_query_param("category", "A+B")` preserves the plus sign. Raw targets are
still useful when the exact URI spelling is part of the fixture.

The helper appends values, including repeated names, and leaves the original
fixture unchanged. The handler below reads all values in order. Add this test
to the same `widget_tests` package:

```moonbit
async test "a catalog filter keeps plus signs and repeated categories" {
  let app = @web.App::new().try_get("/catalog", req => {
    @web.Response::json(req.query().get_all("category"))
  })
  let base = @testkit.TestRequest::new(@http.Get, "/catalog?category=books")
  let filtered = base
    .with_query_param("category", "A+B")
    .with_query_param("category", "Arts & crafts")
  assert_eq(
    filtered.send(app).json(),
    @json.parse("[\"books\",\"A+B\",\"Arts & crafts\"]"),
  )
  assert_eq(base.send(app).json(), @json.parse("[\"books\"]"))
}
```

## Test the wire separately

The in-process driver builds an HTTP/1.1 request object and sends it directly
to the application. It does not parse wire bytes, synthesize transport headers,
enforce driver-specific request upload limits, perform protocol upgrades, or
exercise TCP, TLS, HTTP/2, HTTP/3, reverse proxies, and live SSE reconnection.
Use a bounded socket test with your server for those cases; use a separate
backend instance for database migrations and concurrent writes.

### Streamed uploads

`TestRequest::with_body` supplies buffered bytes for handlers that use
`req.body()` or `req.json()`. It does not attach a request body stream:
`req.body_stream()` returns `None` in TestKit even when the route was
registered with `streaming=true`. This is separate from TestKit's support for
capturing a streamed **response**.

To exercise an HTTP/1.x upload stream without opening a port, pass an
ordinary HTTP request to the driver with `server.ScriptedTransport`.
The [checked upload example](../examples/doc_snippets/streamed_upload_test.mbt)
sends the same three bytes in both fixtures. TestKit takes the handler's
missing-stream branch, while the HTTP driver supplies the stream and the
handler returns `200` with body `3`. Use a real listener when checking timing
or transport behavior.

See the [release gates](PRODUCTION-READINESS.md) for live protocol and provider
checks. Neither application tests nor protocol interoperability checks alone
establish production capacity or recovery behavior.
