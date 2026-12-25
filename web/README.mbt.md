# shanhai/web

The framework layer. This is the package applications import.

- `App` — routes, middleware layers, and a fallback service.
- `Route` / `Service` — a method + pattern + handler.
- `Layer` — middleware: `async (Request, Service) -> Response`.
- `Request` — path, query, headers, body, route params, extensions.
- `Response` — text, html, json, bytes, status and header mutation, cookies.
- `HttpError` — the single error type, mapped to responses.
- Extractors and guards.
- `Request::json`, `Request::form`, `Request::multipart` — decoders for
  JSON, URL-encoded forms, and multipart bodies.
- `App::routes` / `App::route_details` — registration inventories for startup
  logs and schema tooling.
- `App::check` / `App::invalid_patterns` — the startup check that rejects an
  unreachable or shadowed registration before the server binds, so a typo in a
  route pattern fails at boot rather than at the first request. For routes
  with otherwise matching shape and precedence, an earlier unguarded word
  constraint covers a later decimal constraint. A constrained capture can
  also cover an ordinary literal at the same position in a dynamic route:
  for example, register `/collections/{section}/archive/2027` before
  `/collections/{section}/archive/{year:\\d+}`; the broad-first order is
  rejected because the featured-year handler would never run. A nonmatching
  literal such as `overview` remains reachable after the numeric constraint.
  Register the narrower route first to give both reachable paths; matching
  order is unchanged. The analysis remains conservative rather than a
  complete route-overlap solver.
- `App::group` / `RouteGroup` — a path prefix, middleware, and guards shared by
  the routes registered through it.

```moonbit nocheck
///|
let app = App::new()

///|
let app = app.get("/users/{id}", req => {
  Response::json({ "id": req.param("id").unwrap_or("") })
}) catch {
  ...
}

///|
let app = app.wrap(
  Layer::new("log", (req, next) => {
    let res = next.call_or_error(req)
    println(res.inner().status().code.to_string())
    res
  }),
)
```

## Route inventory

Use `app.routes()` for the registered method, pattern, and number of guards.
For per-request metrics, read `req.matched_route_pattern()` in application or
group middleware. For example, requests for `/books/42` and `/books/73` can
both be counted under the registered pattern `/books/{id}`. The value
includes the group prefix and is absent before dispatch or when no registered
route was selected (including the app fallback).

Use `app.route_details()` when you also need each registration's declared body
limit and streaming flag. Both lists follow registration order and include the
full pattern for grouped routes. They inspect registrations without running any
handlers. A `None` body limit means the route did not declare an override; it
does not report the server's effective limit.

```mbt check
///|
test "inspect the declared settings of ordinary registered routes" {
  let app = @web.App::new()
    .try_get("/books", _ => @web.Response::text("catalog"))
    .group("/archive")
    .try_post(
      "/upload",
      _ => @web.Response::text("stored"),
      streaming=true,
      body_limit=512L,
    )
    .done()
  let listed = app.route_details()
  assert_eq(listed.map(entry => entry.route.verb), ["GET", "POST"])
  assert_eq(listed.map(entry => entry.route.pattern), [
    "/books", "/archive/upload",
  ])
  assert_eq(listed[0].body_limit, None)
  assert_eq(listed[1].body_limit, Some(512L))
  assert_false(listed[0].streaming)
  assert_true(listed[1].streaming)
}
```

## Response media types

`Response::text`, `Response::html`, and `Response::json` set Content-Type to
`text/plain; charset=utf-8`, `text/html; charset=utf-8`, and `application/json`,
respectively. `Response::bytes` keeps the supplied bytes and does not set a
Content-Type. Set it explicitly when returning a generated UTF-8 CSV report:

```mbt check
///|
test "a CSV response explicitly labels its already encoded bytes" {
  let csv = b"book,quantity\r\nAtlas,2\r\n"
  let base = @web.Response::bytes(csv)
  let response = base.header("Content-Type", "text/csv; charset=utf-8")
  assert_eq(base.inner().headers().get("Content-Type"), None)
  assert_eq(response.inner().status().code, 200)
  assert_eq(response.inner().headers().get_all("Content-Type"), [
    "text/csv; charset=utf-8",
  ])
  assert_eq(response.inner().body().bytes_of(), csv)
}
```

## Response length

`response.content_length()` reports the byte length of a buffered body or
the declared length of a stream. An unsized stream returns `None`, not zero.
Reading the length does not run the producer, including on a HEAD request.

## Revalidate a buffered response

After choosing a buffered GET/HEAD representation, a handler may set its
own `ETag` and call `response.revalidate_etag(request)`. It checks a single
response tag against the request's `If-None-Match` values with weak comparison
and returns a bodyless 304 when they match. The response keeps its ETag, Vary,
and existing cache policy; payload framing headers are removed on 304.
The handler owns the tag, including updating it for changes and choosing a
different tag for each distinct representation. For the framework's UTF-8
header representation, well-formed non-ASCII tag text such as `"catalog-書架-v1"`
is accepted: each non-ASCII UTF-8 byte is an allowed entity-tag octet
([RFC 9110 §8.8.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-8.8.3)).
Comparison remains exact, without Unicode normalization. U+FFFD is still
rejected because the inbound field decoder cannot distinguish a literal
replacement character from lossy decoding. Use ASCII tags for widest
interoperability; this does not promise arbitrary raw non-UTF-8 octet support.
This is not automatic caching or general precondition evaluation: non-200, non-GET/HEAD, streamed,
upgrade, If-Match, and If-Unmodified-Since cases are left untouched.

Use `response.revalidate_freshness(request)` to opt into date revalidation
as well. Any `If-None-Match` field takes precedence over the date. A single
`If-None-Match: *` checks for a selected current representation, so an eligible
200 becomes 304 even when the handler has not set an ETag. A tag list uses
the same weak comparison as `revalidate_etag`, which still requires a response
ETag. Otherwise, one valid `If-Modified-Since` and one valid
handler-owned `Last-Modified` are compared at whole-second precision; a
response at or before the supplied date returns a 304, retaining both
validators when present. Missing, invalid, or repeated date fields do not
change the response. No timestamps are generated; choose the validators
after selecting the representation.

See [RFC 9110 §13.1.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.3)
and [RFC 9110 §13.1.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.2)
and the [catalog loopback example](../examples/catalog_view/README.md).

## Body decoding and Content-Type

`Request::json()` decodes the body without checking `Content-Type`. Invalid
UTF-8, malformed JSON, or a value that does not fit the requested type becomes
`400`; a body over the decoder's default 2 MiB limit becomes `413`.
Quoted disposition parameters in `Request::multipart()` and
`Request::multipart_stream()` preserve semicolons and decode escaped quotes
and literal backslashes in display metadata. Unquoted and percent text retain
their spelling; the extractor does not choose storage keys. Both readers
ignore MIME preamble prose, recognizing the opening delimiter only at
the start of the body or after CRLF, including when it crosses reads.

For repeated URL-encoded fields, use `req.form().get_all(name)` in
submitted order; see the [live catalog comparison](../examples/catalog_view/README.md).

`Request::form()` and `Request::multipart()` check their respective media
types and return `415` when the header is missing or the type is wrong.

`@web.extract` for `@web.Json[T]` shares the same UTF-8, JSON, shape, and
decoder rules as `Request::json()`; it does not add a separate limit.

For shared validation, `Request::validate_json_rule(rule)` accepts a
root `@validation.JsonFieldRule` (object, array or scalar) with the existing
JSON limit and optional media check. `Request::validate_json(contract)`
remains the object-compatible entry point. Both use the same typed
contract failure and application error formatting. On `streaming=true`
routes, use `Request::validate_json_rule_stream(rule)` to consume the payload
under the same effective cap, then validate one complete JSON document. It
retains number spellings and does not parse incrementally.

`Request::validate_form(contract)` reuses a shared object contract for
buffered URL-encoded string fields and explicit arrays of strings. It preserves
repeated array values, rejects duplicate declared scalar fields, and uses
the same 422 envelope. See [form validation](../docs/EXTRACTORS.md#validate-a-url-encoded-form).

`req.multipart()` (buffered) and `req.multipart_stream()` (streaming route)
distinguish unsupported upload media (415), missing boundary, incomplete
multipart framing or missing field name (400), and a part or route size limit
(413). Read `MultipartReader::next` until `None` to confirm a closing delimiter.
See the
[HTTP upload example and error table](../docs/EXTRACTORS.md#multipart-upload-errors).

Every `App` and `RouteGroup` registration accepts `json_limit=` alongside
`body_limit=`. The default remains 2 MiB; an explicit value must be between 1
and 2147483647, and the effective cap is `min(json_limit, body_limit)` whenever
a body cap is declared. `Request::json()`, `json_value_with_number_repr()`, and
`@web.extract` for `Json[T]` all enforce that effective cap, and
`Request::json_limit()` exposes it to a handler. Invalid registration values
are rejected at startup rather than producing a route that cannot behave as
documented.

For forwarding or application-specific decimal decoding,
`Request::json_value_with_number_repr()` returns an untyped JSON value and
retains each number's original spelling in `Json::Number`'s `repr` field.
For example, it retains `1.2300e-2` as text. The accompanying numeric value
is still a `Double`; use the text with an appropriate decoder when you
need exact decimal arithmetic. This opt-in method shares the usual JSON
body size and error rules and does not change typed JSON extraction.
`Request::validate_json` also retains these spellings so that shared integer
rules inspect the original decimal value, not a rounded Double. Bounds are
still evaluated as Double.

If your JSON endpoint requires `application/json`, check the media type in
the handler before decoding. With `lztxwd6666/shanhai-web/web` and
`lztxwd6666/shanhai-web/http` imported, this example compares only the part before
the first semicolon, ignoring case. `Application/JSON; charset=utf-8` passes.
The check does not validate parameters or accept other JSON media types.

```mbt check
///|
fn counter_app() -> @web.App {
  @web.App::new().try_post("/counter", req => {
    let media_type = req
      .header("Content-Type")
      .unwrap_or("")
      .split(";")
      .next()
      .unwrap_or("")
      .trim()
    if !@http.ascii_eq_ignore_case(media_type, "application/json") {
      raise @web.HttpError::Status(
        code=415,
        message="expected application/json",
      )
    }
    let count : Int32 = req.json()
    @web.Response::json(count)
  })
}

///|
async test "a JSON endpoint can require its media type before decoding" {
  let app = counter_app()
  for
    (header, body, expected) in [
      (None, b"4", 415),
      (Some("text/plain"), b"4", 415),
      (Some("Application/JSON; charset=utf-8"), b"4", 200),
      (Some("application/json"), b"\"four\"", 400),
    ] {
    let headers = @http.Headers::new()
    if header is Some(value) {
      headers.add("Content-Type", value)
    }
    let request = @web.Request::new(
      @http.Request::new(
        verb=@http.Post,
        target="/counter",
        version=@http.Http11,
        headers~,
        body~,
      ),
      [],
    )
    let response = app.handle(request).inner()
    assert_eq(response.status().code, expected)
    if expected == 200 {
      assert_eq(response.body().bytes_of(), b"4")
    }
  }
}
```

## Route groups

A group is a registration-time construct: it joins a prefix to each pattern and
attaches its layers and guards to the routes registered through it. Matching is
unchanged, so grouping costs nothing per request beyond the layers themselves.

```moonbit nocheck
///|
let app = App::new()

///|
// CORS and auth only where they belong, not on every route in the process.
let api = app.group("/api", layers=[cors_layer])

///|
let api = api.get("/notes", list_notes) catch { ... }

///|
let api = api.post("/notes", create_note) catch { ... }

///|
let app = api.done()

///|
let admin = app.group("/admin", guards=[AdminOnly::new()], layers=[audit_layer])

///|
let admin = admin.get("/users", list_users) catch { ... }

///|
let app = admin.done()
```

Groups nest: `outer.group("/v2")` joins the prefixes (`/api/v2`) and stacks the
layers, outer first. Use `outer.group("")` or `outer.group("/")` to attach layers
or guards without adding a path segment. A group's layers run inside the
app-wide layers and outside the handler. If a grouped route fails to compile,
the registration error reports the full pattern, including all group prefixes.

A relative child pattern works with or without a group prefix. For example,
`"books/latest"` registers `/books/latest` in a prefix-free group and
`/catalog/books/latest` under `/catalog`.

For a group under `/catalog`, register the route pattern `""` to serve exactly
`/catalog` with its group middleware. Register `"/"` to serve `/catalog/`
instead. These are distinct paths and can have separate handlers.
At the site root (`app.group("")` or `app.group("/")`), the same `""` index
serves `/`. Naming it with `group.name_route("index", Get, "")` therefore
produces `/` at the root and `/catalog` under that mount. Direct
`app.get("", ...)` is still invalid; the empty pattern is group-relative.

**Migrating:** If a grouped route used `""` and relied on the former trailing
slash, change its route pattern to `"/"` and leave the group prefix unchanged.

## Route-level layers and timeouts

Every `App` and `RouteGroup` registration (`route`, `try_route`, the verb
helpers, and `try_*`) accepts `layers=[...]`: route-specific middleware that
runs only for that matched route after its group layers. The execution order is
fixed: app-wide `wrap` layers (outer to inner), outer group layers, inner group
layers, route layers, then the handler. A route rejected by a guard does not
run its route layers, and framework 404/405/OPTIONS responses do not run group
or route layers. `@middleware.timeout(ms, status=504)` returns a layer that
bounds the inner middleware and handler until they return a `Response`; `ms`
must be positive and `status` an error status (400–599), otherwise it returns
`None`. On deadline the handler is cancelled cooperatively, the timeout
configured status is returned with the safe body `request timed out`, and a
late value from a handler that used `@async.handle_cancellation` for cleanup is
replaced by the timeout response. Streaming bodies produced after the handler
returns are not covered by this deadline.

## Application-level error responses

`App::on_error((req, err) => Response?)` installs a per-application error
formatter. Returning `Some(response)` turns the error into that response (any
status, JSON envelope, headers); returning `None` falls through to the built-in
`HttpError`/`http.BodyError` mapping, then the process-global
`register_error_mapper` fallback, then a safe 500. It covers errors raised by
handlers, middleware, and route layers of that app and stays isolated between
apps behind a `HostRouter`. Framework-generated 404/405/OPTIONS responses are
ordinary responses, not errors, and do not pass through the formatter. A
formatter that raises produces a safe 500 and records a log-only detail in
`ERROR_DETAIL_KEY` containing both the original failure and the formatter
failure; `HttpError::Internal` detail never enters the response body or headers.

**Limit:** a request under the prefix that matches no route is a 404 answered by
the app-wide stack, without the group's layers. Per-prefix 404 middleware would
need a prefix scan on every resolve; register that behavior globally instead.

## Virtual hosts

One listener can serve several hosts. A `HostGuard` on a route group answers
only the requests that name that host; every other host gets a 404 from the
group's routes and reaches the rest of the app.

```moonbit nocheck
///|
let app = App::new()

///|
let shop = app.group("", guards=[HostGuard::{ host: "shop.example", }])

///|
let shop = shop.get("/catalog", catalog) catch { ... }

///|
let blog = shop.done().group("", guards=[HostGuard::{ host: "blog.example", }])

///|
let blog = blog.get("/posts", posts) catch { ... }

///|
let app = blog.done()
```

The guard compares host identities, not the raw `Host` field: the case, the
port, and one trailing dot do not matter, so `Shop.Example:8443` and
`shop.example.` reach the same group. An IPv6 literal keeps its brackets, so
the guard is `[::1]`.

A handler reads the host it was routed by with `Request::host()`, which returns
the same identity (`shop.example`), or `None` when the request names no usable
host.

**Limit:** a request for a host that is not served is a 404, not a 421, and the
host is not part of the route key: every host's routes are scanned in
registration order. A deployment that needs a different certificate per host
registers the certificates with `tls.Context::add_host` and starts the server
with `server.run_tls_with_context`.

For separate applications, use `HostRouter::new(default_app)`, then `with_host`
for an exact host or `with_wildcard_host("*.example.test", app)` for one
ASCII DNS label. Exact matches win, then the one-label wildcard, then the
default app. The wildcard suffix has at least two labels, no port, and a
final label containing an ASCII letter; the normalized hostname is at most
253 characters. The apex and deeper descendants do not match. Once selected,
an app never falls back on a route miss. Existing host-aware listeners share
this selection; HTTP/3 is independently verified with one certificate
covering the actual names. The registry does not select a TLS certificate
or provide authentication.

## Negotiate explicit response representations

`representations` builds one route handler from an ordered list of
`(media_type, handler)` offers. Use bare media types such as
`application/json` and `text/html` as selection keys. An absent Accept field
uses the first offer; an unacceptable request returns 406 unless you supply
a fallback handler. Only the selected handler or fallback runs. Each
response merges `Accept` into its existing `Vary` without replacing `Vary: *`.
If the selected handler or fallback raises, the framework's normal
`Service::call_or_error` boundary also merges `Accept` into the mapped error
response, including one returned by the App's `on_error` formatter. It still
passes the original error to the formatter. The annotation follows the same
rethrown error within the current service boundary; another error object or
another service boundary is independent, even when the application uses
the same Request. Request extensions remain shared. Reusing the exact same
error value within a boundary conservatively retains its negotiated
variation.

Each handler remains responsible for its response status, body and
`Content-Type`, including any parameters. The offer keys do not negotiate
media parameters. Configuration errors report empty, invalid, or duplicate
offers before you register the route. The runnable
[catalog preview](../examples/catalog_view/README.md) verifies default HTML,
weighted plain text, and 406 with `Vary: Accept` on real HTTP responses.
The [receipt preview](../examples/catalog_view/README.md) additionally checks
a real 404 for an unavailable plain-text receipt when the HTML preview is
available at the same request target, and verifies `Vary: Accept` on both.

## Named reverse paths and route priority

Within a group, call `group.name_route(name, method, pattern)` after registering
the route, using its group-relative pattern. The returned group keeps the same
prefix, layers, and guards, so you can continue registering routes. Names are
unique across the application, including other groups. To name a catch-all, use
`App::name_route_with_tail` with the full pattern after `done()`.

```mbt check
///|
test "name a route without leaving its group" {
  let app = @web.App::new()
    .group("/teams/{team}")
    .group("/reports")
    .try_get("/latest", _ => @web.Response::text("latest"))
    .name_route("latest-report", @http.Get, "/latest")
    .try_get("/archive", _ => @web.Response::text("archive"))
    .done()
  assert_eq(
    app.url_for("latest-report", params=Map([("team", "design")])),
    "/teams/design/reports/latest",
  )
}
```

For a startup manifest, `app.named_routes()` returns a fresh array of
`(name, NamedRouteInfo)` pairs in lexicographic order by name. It keeps aliases
and the full pattern as registered, omits unnamed routes, and runs no guards
or handlers. It doesn't select which names to publish in OpenAPI.

`app.url_for` formats the named route's pattern. It does not reserve the
generated path for that route or run its guards. For example, if a catalog
has both `/books/{slug}` and `/books/latest`, the value `latest` produces
`/books/latest`, which goes to the static handler. If a link must reach the
dynamic handler, don't use slugs reserved by static routes or ruled out by
its guards. The same limitation applies to `url_for_with_tail`.

`DecimalParamGuard::for_pattern(pattern, name)` checks that the declared
capture names exactly one ordinary or constrained single segment. A
`{name:\\w+}` word capture can use this guard to restrict dispatch to decimal
digits; a digit-constrained pattern is also recognized. Duplicate names
(including mixed constrained/unconstrained captures) and catch-alls are
not accepted as the guard's single parameter. The guard does not alter
`url_for` or parse the integer; the handler may call `param_typed` afterward.

```moonbit nocheck
///|
async test "a named reverse path follows normal route priority" {
  let app = App::new()
    .try_get("/books/{slug}", req => {
      Response::text("book:" + req.param("slug").unwrap_or(""))
    })
    .try_get("/books/latest", _ => Response::text("latest books"))
    .name_route("book", @http.Get, "/books/{slug}")
  for
    (slug, expected) in [
      ("latest", b"latest books"),
      ("summer", b"book:summer"),
    ] {
    let target = app.url_for("book", params=Map([("slug", slug)]))
    assert_eq(target, "/books/" + slug)
    let request = Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let response = app.handle(request).inner()
    assert_eq(response.status().code, 200)
    assert_eq(response.body().bytes_of(), expected)
  }
}
```


## Shared query validation

`Request::validate_query(contract)` decodes a URL query and validates its
strings and repeated string arrays with a `JsonObjectContract`. It needs
no request body or media type, does not coerce scalar values, and preserves
array order even for one value. Query parsing uses the normal request
decoder; contract violations use the standard versioned 422 envelope.
Unknown names follow the contract's open or closed policy. As with forms,
unsupported field kinds report a `FormContractError` rather than coercing.
The same contract can be passed to the named-route OpenAPI builder.


### Required typed query fields

`Request::query_typed` parses one required, decoded query field using the
same `FromParam` implementation as path parameters. For example:

```moonbit nocheck
///|
let limit : Int32 = req.query_typed("limit")

///|
let available : Bool = req.query_typed("available")
```

Missing, repeated and unparseable fields return a 400 instead of silently
choosing a value or default. Booleans use the existing `FromParam` spellings:
`true` / `1` and `false` / `0`. Application constraints (such as a positive
limit) remain separate. For an optional or intentionally repeated field,
use `req.query()` and the existing `Query` accessors. `query_int` and
`query_or` keep their existing convenience behavior.

`Request::form_typed` uses the same conversion and one-value rule for a
required URL-encoded field. It preserves the media-type and decoding checks
of `Request::form`; a missing, repeated or unparseable field is 400.
Repeated form fields remain accessible with `req.form().get_all(...)`.
The existing `validate_form` contract still validates string or string-array
fields without coercion. Use typed extraction only where the handler
explicitly requests the target type.

`async Request::form_stream(limit~)` reads a complete URL-encoded form from a
streaming route's `Payload` before decoding it. Set an explicit positive
limit appropriate to the form and keep the route body limit in place. This
uses memory for the complete form; it is not zero-copy or a field-at-a-time
parser. It consumes the payload once. Buffered requests use the same
media/decode behavior and limit. The returned `Form` uses the normal
accessors. Use `Request::validate_form_stream(contract, limit~)` to consume
the same bounded payload and apply the shared form contract in one step,
with the same versioned 422 envelope and no coercion.


For diagnostics, `Request::wire_protocol()` reports the protocol on the
server's own connection (HTTP/1.0, HTTP/1.1, HTTP/2, or HTTP/3). In contrast,
`Request::version()` keeps reporting the underlying HTTP/1 message
representation. Forwarded headers and a proxy's prior connection do not
rewrite the wire protocol; do not use it as authentication.

`Response::stream_with_trailers` supplies required completion-only custom
`x-` metadata on unknown-length responses. The existing `BodySink` is unchanged;
see [protocol support and limitations](../docs/PROTOCOL.md#streamed-response-trailers)
for willingness, optional HTTP/3 provider support and unsupported transports.
