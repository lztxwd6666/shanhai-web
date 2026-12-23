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
  "lztxwd6666/shanhai-web/http",
  "lztxwd6666/shanhai-web/testkit",
  "lztxwd6666/shanhai-web/web",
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

## Test virtual-host routing

To verify which app handles a request, pass the real router to
`TestRequest::send_host(router)` and set the `Host` header explicitly.
This goes through normal app selection and middleware with the same capture
and timeout limits as `send(app)`. For example, if staff have a separate
catalog app with a middleware marker:

```moonbit
let response = @testkit.TestRequest::new(@http.Get, "/catalog")
  .with_header("Host", "staff.catalog.localhost")
  .send_host(router)
assert_eq(response.status(), 203)
assert_eq(response.text(), "staff")
assert_eq(response.header("x-catalog-tenant"), Some("staff"))
```

This tests HTTP app selection, not TLS certificate or SNI selection. Use the
[verified vhost example](../examples/vhost/README.md#verify-wildcard-precedence-over-https)
for an independent HTTPS wire check.

## Test the wire separately

The in-process driver builds an HTTP/1.1 request object and sends it directly
to the application. It does not parse wire bytes, synthesize transport headers,
enforce driver-specific request upload limits, perform protocol upgrades, or
exercise TCP, TLS, HTTP/2, HTTP/3, reverse proxies, and live SSE reconnection.
Use a bounded socket test with your server for those cases; use a separate
backend instance for database migrations and concurrent writes.

### Streamed uploads

`TestRequest::with_body` supplies buffered bytes. To test a handler that
reads `req.body_stream()`, attach a stream explicitly:

```moonbit
async test "an upload handler reads in bounded chunks" {
  let app = @web.App::new().try_post("/upload", req => {
    let stream = req.body_stream().unwrap()
    let mut received = 0
    while stream.read(max_len=2) is Some(part) {
      received += part.length()
    }
    @web.Response::text(received.to_string())
  }, streaming=true)
  let response = @testkit.TestRequest::new(@http.Post, "/upload")
    .with_body_chunks([b"abc", b"de"])
    .send(app)
  assert_eq(response.text(), "5")
}
```

Each send starts a fresh stream, and the reader can split chunks to honor
its requested read size. An empty list attaches a stream at EOF. Calling
`with_body`, `with_json`, or `with_form` switches the fixture back to
buffered input. This tests the handler, not how a server frames or limits
uploads. For HTTP/1.x driver behavior without opening a port, use
`server.ScriptedTransport`, as in the
[checked upload example](../examples/doc_snippets/streamed_upload_test.mbt).

## Time and scheduling in tests

Tests must not depend on real-clock second boundaries, fixed `sleep` guesses
for task ordering, or a retry loop whose wall-clock budget is close to the
behavior under test. The rules:

- **Pin or inject the clock when the API accepts it.** Pass a fixed `now` to
  `sign_cookie_at` / `verify_cookie_at`, an explicit `now_unix_nano` to OTLP
  encoders, an injected clock to rate-limit policies, and an explicit `Date`
  header when comparing two independent head writes
  (`http/head_writer_wbtest.mbt`, `http/stream_head_test.mbt`,
  `server/h3_wbtest.mbt`).
- **Wait on a state, not on elapsed time.** Coordinate tasks with a
  `@async.Semaphore` gate, a signal flag plus a `@async.pause()` loop, or a
  bounded polling helper with an explicit deadline (`accept_wait_until`,
  `wait_until_true`, `ws_wait_until`, `wait_for`, and peer `/stats` polling).
  `@async.sleep` must not be used to "give" another task time to reach a state.
- **Timeout tests use a wide margin.** A sleeping or blocked stand-in must
  outlive the tested deadline by a large factor (for example a 10 s stalling
  read against a 100 ms deadline) and a deadline test's own safety timer must
  sit well above the deadline. Tests must not assert that an in-flight task
  has not finished after a sleep close to its own duration; gate the task
  instead.
- **Cross-process timers or external clocks need documented margins.** When a
  peer or a Redis server owns the timer, the wait must leave a generous
  margin on every side of the boundary and carry a comment explaining it.
- **Timer-deadline ordering is the only accepted `sleep` rationale.** A test
  that relies on a 20 ms tick firing before a 200 ms wait may do so because
  deadlines fire in order; state that in a comment (see
  `ws/keepalive_test.mbt`, `ws/conn_test.mbt`).
- **Repeated runs are part of the contract.** Time-sensitive tests must pass
  consecutive `moon test --target native`, `--release`, and `--target wasm`
  runs; a recomputed `Date` or a sleep-based ordering race is a defect in the
  test, not a flake to retry.

Audit of `*_test.mbt` / `*_wbtest.mbt` (2026-12-19):

- **Fixed clock or explicit time value:** `middleware/session_expiry_test.mbt`,
  `middleware/rate_limit_store_test.mbt`,
  `middleware/rate_limit_composition_test.mbt`,
  `middleware/rate_limit_identity_test.mbt`,
  `middleware/token_bucket_tick_test.mbt`, `server/drain_wbtest.mbt` (injected
  elapsed/delay), `observe/otlp_families_test.mbt`,
  `observe/otlp_labels_test.mbt`, `observe/otlp_limit_wbtest.mbt`,
  `http/head_writer_wbtest.mbt`, `http/stream_head_test.mbt`,
  `server/h3_wbtest.mbt`, `http/gap_test.mbt`, `server/gap_test.mbt`.
- **Stalled work behind an explicit shorter deadline:** `testkit/deadline_test.mbt`,
  `testkit/testkit_wbtest.mbt`, `client/http2_get_once_test.mbt`,
  `client/send_http_via_proxy_loopback_wbtest.mbt`, `client/live_test.mbt`,
  `client/h2_mux_live_wbtest.mbt`, `ws/client_opening_exchange_test.mbt`,
  `ws/serve_test.mbt`, `ws/e2e_tests/ws_shutdown_test.mbt`,
  `ws/keepalive_test.mbt`, `ws/conn_test.mbt`, `sse/run_test.mbt`,
  `sse/finish_error_test.mbt`, `server/accept_wbtest.mbt`,
  `server/tls_policy_test.mbt`, `server/h2_idle_test.mbt`, `server/h2_test.mbt`,
  `server/h2_slowwrite_wbtest.mbt`, `server/h2_shutdown_test.mbt`,
  `server/h2_shutdown2_test.mbt`, `server/h2_shutdown3_test.mbt`,
  `server/h2_shutdown4_test.mbt`, `server/h2_stream_shutdown_wbtest.mbt`,
  `server/h2_lock_wbtest.mbt`, `server/lockwrite_wbtest.mbt`,
  `server/takeover_test.mbt`, `server/lifecycle_test.mbt`,
  `server/request_boundary_test.mbt`, `server/h3_shutdown_test.mbt`,
  `server/tls_tests/tls_shutdown_test.mbt`,
  `db/postgres/transaction_cleanup_wbtest.mbt`, `server/h2_credit_wbtest.mbt`.
- **Converted from fixed sleeps to deterministic sync:** `server/lockwrite_wbtest.mbt`
  (writer signals lock entry, test yields with `@async.pause()`),
  `server/accept_wbtest.mbt` (handler gate plus listener-close polling),
  `client/h2_mux_live_wbtest.mbt` (peer statistics polling; the loopback peer
  sends GOAWAY before the response bytes),
  `client/https2_redirect_wbtest.mbt` and `middleware/rate_limit_redis_test.mbt`
  (widened deadline/window margins with comments),
  `server/tls_policy_test.mbt` (malformed first record now tests the
  handshake failure path immediately instead of waiting out the deadline).
- **Real-time margins with a documented reason:** `server/drain_wbtest.mbt`,
  `server/h2_idle_test.mbt`, `server/h2_credit_wbtest.mbt`,
  `server/h2_test.mbt` (`drive_h2` settle window),
  `middleware/rate_limit_redis_test.mbt`, `client/https2_redirect_wbtest.mbt`,
  `http/date_header_test.mbt` (monotonic floor bracket).
- **Retired manual fixture:** `client/http2_sequential_wbtest.mbt` and
  `client/interop/h2_sequential_smoke.py` were removed on 2026-12-21. Their
  session/pool expectations predated default HTTP/2 multiplexing; the active
  client loopback evidence is `scripts/load/client_default_loopback.py`.

See the [release gates](PRODUCTION-READINESS.md) for live protocol and provider
checks. Neither application tests nor protocol interoperability checks alone
establish production capacity or recovery behavior.
