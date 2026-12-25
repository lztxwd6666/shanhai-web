# Handlers and Extractors

A generic `Handler<Args>` style gives handler parameters typed values by picking
an arity-1, arity-2, or arity-3 implementation from the tuple of extractor types
in the function signature. MoonBit cannot express that — it has no generic trait
parameters, no associated types, and no trait impls for function types — so
Shanhai uses an explicit-method style instead and documents the mapping.

## The one handler shape

```moonbit
type Handler = async (Request) -> Response   // may raise; the effect is inferred
```

Every route is registered with this shape:

```moonbit
let app = app.get("/users/{id}", req => {
  let id = req.param("id").unwrap_or("")
  @web.Response::json({ "id": id })
}) catch { _ => return }
```

## Extraction

| What | Shanhai |
|---|---|
| Path parameter | `req.param("id") : String?` |
| Query string | `req.query() : @http.Query` |
| JSON body | `let v : T = req.json()` |
| Raw body | `req.body() : Bytes` |
| Body as UTF-8 | `let s : String = @web.extract(req)` |
| Header | `req.header("name")` / `req.require_header("name")` |
| Request itself | the `Request` argument |

A custom `Extractor` that raises a non-`HttpError` is treated as an internal
failure: the client gets the safe `500 internal server error` response and the
error text is kept only in the log-only `ERROR_DETAIL_KEY` request extension.

`req.json()` decodes a JSON body into a type that implements `@json.FromJson`.
The decoder defaults to 2 MiB; any route registration can set a per-route
`json_limit=` (validated at registration and bounded by that route's
`body_limit=`) and `req.json_limit()` exposes the effective cap.
To read other parts of a request into a custom type, implement
`@web.Extractor` and call `@web.extract(req)`. Implementing `Extractor` alone
does not make the type a JSON decoder.

```moonbit
pub(open) trait Extractor {
  fn extract(req : Request) -> Self raise
}
```

This example reads the `page` query parameter. A missing value, a value that
is not an integer, or one outside the `Int32` range falls back to `1`.
`query_int` returns an `Int64`, so check its range before converting.

```moonbit
pub struct Page(Int32)

pub impl @web.Extractor for Page with fn extract(req) {
  match req.query_int("page") {
    Some(n) if n >= -2_147_483_648L && n <= 2_147_483_647L => Page(n.to_int())
    _ => Page(1)
  }
}

fn page_app() -> @web.App {
  @web.App::new().try_get("/items", req => {
    let page : Page = @web.extract(req)
    let Page(number) = page
    @web.Response::text(number.to_string())
  })
}
```

## Why not `Handler<Args>`?

Three concrete MoonBit limitations, each verified against the toolchain:

1. **No associated types.** `trait FromRequest { type Error; type Future }` does
   not parse.
2. **No generic traits.** `trait Container[T]` does not parse; traits take no
   type parameters.
3. **No impls for function types.** `impl Handler for ((Int) -> Int)` fails with
   "Invalid type for self: must be a type constructor".

The tuple-extractor trick depends on all three. Shanhai avoids
compensating hacks (such as a fixed family of `Handler1`/`Handler2` traits with
duplicated bodies) because the explicit-method style is shorter at the call site
and produces better diagnostics.

## Errors

`req.json()` raises `HttpError::BadRequest` for malformed JSON, and
`HttpError::PayloadTooLarge` for a body over the cap. A handler that calls a
raising extractor handles the error with `catch`/`try` (a closure that raises
still satisfies `Handler`, because MoonBit infers the effect), and
`Service::call_or_error` turns any error that does escape into the matching
response.

### Read repeated form fields

Use `req.form()` for a buffered `application/x-www-form-urlencoded`
submission. Unlike `req.json()`, this extractor checks its own request
media type. Use `form.get_all("item")` when repeated fields are meaningful;
the resulting values retain submitted order. Set a route body limit and
validate the count and allowed values in the handler.

The [catalog comparison example](../examples/catalog_view/README.md) serves
an actual HTML form with two selectors named `item`, submits them using
an independent URL encoder, and renders the same two escaped cards in the
submitted order. It has no persistent side effects.

### Multipart upload errors

Call `req.multipart()` on a buffered route or `req.multipart_stream()` on a
`streaming=true` route. Both return parsed parts. On either route:

| What the handler sees | HTTP status |
|---|---|
| Missing Content-Type or a different media type, such as a URL-encoded form | 415 |
| Missing boundary parameter, incomplete multipart opening/closing delimiter, or a part with no field name | 400 |
| Multipart part-count or size limit exceeded | 413 |

A separate route `body_limit=` still bounds the whole HTTP body. If a streamed
read discovers that the route cap was exceeded, the error keeps the transport’s
limit and observed size. A transport timeout is not a multipart size error.
The collecting method retains all returned parts; use `MultipartReader::next`
to consume them one at a time. Keep calling `next` until it returns `None`
to confirm the closing delimiter; a previously yielded part does not establish
that the whole form is complete. Like the buffered parser, the streaming reader
also recognizes a closing-only body as containing zero parts. An ordinary
midline occurrence of the boundary token in a file must stay part of the
payload. For example, with boundary `Catalog`, both extractors return the
exact bytes of `maps--Catalog` followed by the file's own CRLF, excluding
only the framing CRLF.

To independently check just the valid original and marker-containing
two-part uploads, run:

```sh
moon run server/multipart_interop --target native --frozen --deny-warn -- --literal-boundary
```

The Python standard-library MIME parser and HTTP peer verify the UTF-8 title,
display filename, media type, and exact file bytes on both routes.

Run the paired buffered/streaming routes with an independent Python HTTP client:

```sh
moon run server/multipart_interop --target native --frozen --deny-warn
```

### Verify ordinary MIME preamble text

RFC 2046 §5.1.1 permits preamble text before the first delimiter line.
With boundary `Catalog`, a line such as `Upload uses --Catalog` is not
itself a boundary line. Both buffered and streaming readers disregard it
and start at the following line's actual delimiter. The streaming scan
preserves a partial CRLF-prefixed opening across reads; the existing
route and parser limits are unchanged.

```sh
moon run server/multipart_interop --target native --frozen --deny-warn -- --preamble
```

The independent Python MIME parser accepts the 216-byte two-part fixture.
The two owned HTTP routes verify the same UTF-8 title, filename, media type,
and exact file bytes (including the file's final CRLF) under the existing
256-byte route cap. This is an opening-delimiter check, not general
multipart conformance.

### Verify quoted display filenames

A MIME quoted disposition field may contain an escaped double quote or
literal backslash. Both extractors decode these pairs in field names and
display filenames; unquoted values, percent text and other characters keep
their spelling. These are client-supplied labels, never storage paths.

```sh
moon run server/multipart_interop --target native --frozen --deny-warn -- --quoted-filename
```

The independent standard-library MIME parser and HTTP peer check the same
two small valid uploads to buffered and streamed routes, including the
decoded display filename `Field "Notes".txt`, the UTF-8 title, media type
and original payload bytes.

### Check the request media type and negotiate the response

`Content-Type` describes the body the caller sent. `Accept` says which response
representations the caller wants. `req.json()` does not check either header.
In this buffered `POST /counter` example, the HTTP driver enforces the route's
8-byte example cap before calling the handler; choose a limit that fits your
actual endpoint. The handler checks the two headers separately, then decodes a
JSON integer.

```moonbit
fn negotiated_counter() -> @web.App {
  @web.App::new().try_post(
    "/counter",
    req => {
      let media = req
        .header("Content-Type")
        .unwrap_or("")
        .split(";")
        .next()
        .unwrap_or("")
      if !@http.ascii_eq_ignore_case(
          @http.trim_field_ows(media),
          "application/json",
        ) {
        raise @web.HttpError::Status(
          code=415,
          message="expected application/json",
        )
      }
      if req.negotiate_media_type(["application/json"]) is None {
        return @web.Response::text("no acceptable response")
          .status(406)
          .vary("Accept")
      }
      let count : Int32 = req.json()
      @web.Response::json(count).vary("Accept")
    },
    body_limit=8L,
  )
}
```

| Request | Result |
|---|---|
| Body exceeds the route's byte cap | `413` before dispatch, regardless of either media header |
| Body within the cap but `Content-Type` is missing or not `application/json` | `415` |
| JSON input media type but `Accept` rules out the only offered response | `406` from the handler |
| Both media checks pass but JSON syntax or shape is wrong | `400` from `req.json()` / `validate_json` |
| `validate_json(contract, require_content_type=true)` sees a wrong/missing media type | `415` before decoding |
| Body is valid JSON but violates contract rules | `422` `errors_to_json` envelope |
| Valid integer JSON and an acceptable response (including absent `Accept`) | `200` with JSON |

The input check ignores media type case and parameters; it does not validate
parameters or accept other JSON-suffixed subtypes. The two negotiated
outcomes include `Vary: Accept`. The [checked example](../examples/doc_snippets/request_media_test.mbt)
uses the HTTP/1.1 driver with an in-memory transport, because dispatching an
already-buffered request directly to the app does not run the transport's
body limit.

## Validation

`validation` is a pure leaf package. Its rules return `Violation?`, and
`Array::filter_map` collects every failure in declaration order. Use
`required` for key presence, `string_length` for Unicode code points,
`int_range` for inclusive integer bounds and `one_of` for exact string
membership. Custom rules return the same record.

The contract is two-stage:

1. **Decode before validating.** `req.json()` answers `400` when the body is
   not UTF-8, is not JSON, or does not match the shape of the target type.
   That path is unchanged: a shape failure is one `400` with no field detail.
2. **A decoded value is checked by rules.** A value that decoded cleanly can
   still violate a domain rule; that is a `422` envelope, and it carries
   *every* violation at once.

To aggregate `missing` and other structural failures, decode into
`Map[String, @json.Json]`: the JSON object is the decoded value, and a rule
can inspect a key's presence. A typed DTO can only run **value** rules,
because its shape has already been enforced by the decoder.

This signup checks that `age` is present and limits string names to ten Unicode
code points. For example, `123456789🌊` is ten code points even though it occupies
eleven UTF-16 code units. The example returns `204` when there are no violations.

```moonbit
fn signup_errors(
  body : Map[String, @json.Json],
) -> Array[@validation.Violation] {
  let rules : Array[(Map[String, @json.Json]) -> @validation.Violation?] = [
    body => @validation.required(["age"], body.get("age")),
    body => {
      match body.get("name") {
        Some(@json.Json::String(name)) =>
          @validation.string_length(["name"], name, max=10)
        _ => None
      }
    },
  ]
  rules.filter_map(rule => rule(body))
}

fn validated_signup(body : Map[String, @json.Json]) -> @web.Response {
  let errors = signup_errors(body)
  if errors.is_empty() {
    return @web.Response::no_content()
  }
  @web.Response::json(@validation.errors_to_json(errors)).status(422)
}

let app : @web.App = @web.App::new().try_post("/signup", req => {
  let body : Map[String, @json.Json] = req.json()
  validated_signup(body)
})
```

A `Violation` is `path` (unescaped RFC 6901 tokens, `[]` for the root),
`code` (an append-only ASCII token: `missing`, `length`, `range`, `one_of`,
`pattern`, `cross_field`), and `args` (structured detail). The envelope
renders `path` as a JSON Pointer and is versioned:

```json
{"schema_version":1,"errors":[{"path":"/age","code":"missing","args":{}}]}
```

### Exact integer arguments

The envelope preserves the JSON values supplied in `args`. The built-in
`int_range` rule uses JSON numbers from -2^53 through 2^53 (inclusive) and
decimal strings outside that range. Use `@validation.int64_arg` in custom rules
to follow the same convention. The generic `@json.to_json` conversion for
`Int64` produces a string even for `10L`, and converting to `Double` can round
a large integer.

This cross-field rule rejects a requested quota over the allowed limit.
The resulting JSON keeps the limit as a number and the large request as an
exact decimal string. Run the example in a test file in a package that
imports `lztxwd6666/shanhai-web/validation`.

```moonbit
///|
fn quota_error(requested~ : Int64, limit~ : Int64) -> @validation.Violation? {
  if requested <= limit {
    return None
  }
  Some(@validation.Violation::{
    path: ["quota"],
    code: "cross_field",
    args: {
      "limit": @validation.int64_arg(limit),
      "requested": @validation.int64_arg(requested),
    },
  })
}

///|
test "a custom quota error preserves exact integer argument types" {
  assert_true(quota_error(requested=10L, limit=10L) is None)
  let error = quota_error(requested=9007199254740993L, limit=10L).unwrap()
  assert_eq(
    @validation.errors_to_json([error]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/quota\",\"code\":\"cross_field\",\"args\":{\"limit\":10,\"requested\":\"9007199254740993\"}}]}",
  )
}
```

### Optional messages

To add a sentence next to the code, pass `message=`: the closure returns
`String?`, and returning `None` leaves the envelope byte-for-byte neutral.
Locale is captured by the closure; the package does not know what a locale is.
To localize the same signup response, call `localized_signup(body, locale)`
in the route instead. The catalog lets a regional tag such as `zh-Hans-CN`
fall back to `zh`. The empty default table leaves untranslated errors neutral.
The rules and status codes stay the same.

```moonbit
///|
let signup_messages : @i18n.Catalog = @i18n.Catalog::new(default="en", locales=[
  ("en", []),
  ("zh", [("length", "长度超出上限")]),
  ("ja", [("length", "長さが上限を超えています")]),
]) catch {
  _ => abort("invalid static signup translations")
}

///|

///|
/// docs/EXTRACTORS.md: add optional messages without changing validation.
fn localized_signup(
  body : Map[String, @json.Json],
  locale : String,
) -> @web.Response {
  let errors = signup_errors(body)
  if errors.is_empty() {
    return @web.Response::no_content()
  }
  let tag = @i18n.LanguageTag::parse(locale)
  let translate = fn(error : @validation.Violation) -> String? {
    tag.bind(lang => signup_messages.message(lang, error.code))
  }
  @web.Response::json(@validation.errors_to_json(errors, message=translate)).status(
    422,
  )
}
```

For an object body, `Request::validate_json(contract, require_content_type~=false)`
is the opt-in one-step path: it decodes with the route's effective JSON limit,
returns the decoded `@json.Json`, and maps contract violations through
`JsonValidationError` to the versioned `422` envelope. `400` (syntax/UTF-8),
`413` (over the route limit), and `415` (only when `require_content_type=true`
and the media type is missing/wrong) stay distinct. `JsonObjectContract::new`
accepts a `rules` map (`JsonFieldRule::String/Integer/Number/Array/Object/Kind`)
so the same declaration drives validation and OpenAPI `enum`, length, range,
array-bound, and nested schemas; invalid rule configuration raises typed
errors. For a different root shape, pass a `JsonFieldRule` directly to
`req.validate_json_rule(rule, require_content_type=true)`. This uses the
same decoder, media/size checks, number text, and error formatter as the
object-specific method.

On a `streaming=true` route, call
`req.validate_json_rule_stream(rule, require_content_type=true)`. It consumes
the payload under the same effective route JSON limit, then decodes and
validates one complete document. It accepts already-buffered requests too;
it is not an incremental JSON parser. The [live catalog](../examples/openapi_fixture/README.md)
uses one array rule for its streamed batch handler and OpenAPI schema, while
the original object write path retains its buffered method.

The framework does not run rules automatically for you: `Route` carries no
schema metadata, and a global middleware would need global state, which the
SO_REUSEPORT multi-process model rules out. `HttpError` gains no variant; the
`422` is `Response::json(...).status(422)`.

## Multiple extractors in one handler

Extract them sequentially; each is a cheap accessor on the already-parsed request:

```moonbit
let app = app.post("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => return @web.Response::text("missing id").status(400)
  }
  let payload : Map[String, @json.Json] = req.json() catch {
    _ => return @web.Response::text("bad json").status(400)
  }
  ignore(payload)
  @web.Response::json({ "id": id })
}) catch { _ => return }
```

A `handler2`-style adapter does not exist and is not planned: MoonBit has no
bound generic function types, so a fixed family of `Handler1`/`Handler2` traits
would duplicate bodies for no call-site gain. Typed path parameters are covered
instead by `Request::param_typed[T]` (`FromParam` for `String`/`Int64`/`Int32`/
`Bool`), which parses and validates a segment in one step and answers `400` on a
bad value. See [ROADMAP.md](ROADMAP.md) Phase 2e.

## Validate a URL-encoded form

Use `Request::validate_form(contract)` for an already buffered body. On a
streaming route, call `req.validate_form_stream(contract, limit=512L)`
from the async handler instead. It consumes one
bounded form payload and applies exactly the same property rules and
versioned validation envelope. Keep the route's `body_limit` in place;
the method's input limit is an additional bound. Neither API coerces
form scalars or arrays.

`req.validate_form(contract)` decodes a normal URL-encoded form and validates
its object with the same `JsonObjectContract` used for an OpenAPI form schema.
Declare a `String` property for a single field or an `Array` with an explicit
string item rule for repeated fields. Arrays keep submission order, even
for one occurrence. A repeated declared single field is rejected, and
values are never coerced to numbers or booleans. Unsupported declared
shapes raise configuration errors; use `req.form()` for custom decoding.

Open contracts retain unknown names as a string or, for repeated names,
a string array. Closed contracts reject them. Missing properties and
constraint violations use the versioned 422 envelope shared with JSON
validation. Existing form media-type and decoding behavior is unchanged.
See the [live catalog form](../examples/openapi_fixture/README.md).

## Verify ordered query and form pairs

Query and URL-encoded form decoders both retain repeated names in input
order. To check the full pair lists independently of application validation,
run the native fixture and Python standard-library checker:

```sh
moon build scripts/form_pairs_probe --target native --frozen --deny-warn
python3 -B scripts/check_form_pairs.py \
  _build/native/debug/build/scripts/form_pairs_probe/form_pairs_probe.exe
```

The checker uses eight valid rows containing interleaved repeats, blank
values, UTF-8 and literal delimiters. It compares both decoded pair lists
against Python's `urllib.parse.parse_qsl`, then parses Shanhai's encoded
query back in Python and checks the same list. The check compares decoded
values, not equivalent wire spellings such as `+` and `%20`. It uses no
listener and makes no performance or malformed-input claims.
