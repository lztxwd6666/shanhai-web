# Handlers and Extractors

actix-web gives handler parameters superpowers through `Handler<Args>`: the
framework picks the right arity-1, arity-2, or arity-3 implementation by looking
at the tuple of extractor types in the function signature. MoonBit cannot express
that — it has no generic trait parameters, no associated types, and no trait impls
for function types — so Shanhai takes a different route and documents exactly
what changes.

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

| What | actix-web | Shanhai |
|---|---|---|
| Path parameter | `web::Path<String>` | `req.param("id") : String?` |
| Query string | `web::Query<T>` | `req.query() : @http.Query` |
| JSON body | `web::Json<T>` | `let v : T = req.json()` |
| Raw body | `web::Bytes` | `req.body() : Bytes` |
| Body as UTF-8 | `String` | `let s : String = @web.extract(req)` |
| Header | `web::Header<T>` | `req.header("name")` / `req.require_header("name")` |
| Request itself | `HttpRequest` | the `Request` argument |

`req.json()` decodes a JSON body into a type that implements `@json.FromJson`.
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

The tuple-extractor trick in actix depends on all three. Shanhai avoids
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

## Validation

`validation` is a pure leaf package. Its rules return `Violation?`, and
`Array::filter_map` collects every failure in declaration order. Use
`required` for key presence, `string_length` for Unicode code points,
`int_range` for inclusive integer bounds and `one_of` for exact string
membership. Custom rules return the same record.

The contract is two-stage:

1. **The body is decoded first.** `req.json()` answers `400` when the body is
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
imports `shanhai/shanhai/validation`.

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

The framework does not run rules for you: `Route` carries no schema metadata,
and a global middleware would need global state, which the SO_REUSEPORT
multi-process model rules out. `HttpError` gains no variant; the `422` is
`Response::json(...).status(422)`.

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
