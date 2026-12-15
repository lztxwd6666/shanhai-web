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

The generated Tasks project uses the same API against an in-memory SQLite
database. Run `moon test cmd/main --target native` from a generated project.

## Test the wire separately

The in-process driver builds an HTTP/1.1 request object and sends it directly
to the application. It does not parse wire bytes, synthesize transport headers,
enforce driver-specific request upload limits, perform protocol upgrades, or
exercise TCP, TLS, HTTP/2, HTTP/3, reverse proxies, and live SSE reconnection.
Use a bounded socket test with your server for those cases; use a separate
backend instance for database migrations and concurrent writes.

See the [release gates](PRODUCTION-READINESS.md) for live protocol and provider
checks. Neither application tests nor protocol interoperability checks alone
establish production capacity or recovery behavior.
