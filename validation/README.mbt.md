///|
# shanhai/validation

This pure package also runs on `wasm-gc`. The [consumer example](../scripts/wasmgc_validation/README.md)
uses the same contract and error envelope as native and linear-memory Wasm.

Import `lztxwd6666/shanhai-web/validation` to check a decoded request body with
pure functions.

- **`Violation`** — one rejection: the `path` of the offending value (unescaped
  RFC 6901 tokens, `[]` for the root), a stable `code`, and the `args` that
  explain it.
- **`errors_to_json`** — renders a list of violations into the versioned
  envelope a handler returns as `422`.

Each rule returns `Some(violation)` on failure and `None` on success:

- `required(["age"], body.get("age"))` checks presence, not truthiness.
  A JSON null is present; this rule does not check the field type.
- `required_at(["profile", "names", "0", "family"], body)` follows literal
  object keys and zero-based array indices in decoded JSON. Pass unescaped
  tokens, not a pointer string. A missing key or index, or a value you cannot
  traverse, reports `missing` at the requested path. A JSON null at the end
  is present, and an empty path refers to the root. Array indices follow
  [RFC 6901 §4](https://datatracker.ietf.org/doc/html/rfc6901#section-4).
- `json_at(path, body)` reads the value using the same tokens as
  `required_at`. It returns `None` for an unresolved path and
  `Some(@json.null)` for explicit null. Pass its result to `json_type`
  to check a nested field. Objects and arrays are not copied.
- `json_type(["name"], body.get("name"), expected=JsonKind::String)` checks
  a present JSON field without coercion. It skips omitted keys, so combine it
  with `required` when a field is mandatory. JSON null has its own kind.
- `string_length(["name"], name, min=1, max=20)` counts Unicode code points,
  not bytes or UTF-16 units. It does not trim or normalize the input.
- `array_length(["languages"], selections, min=1, max=2)` counts array
  elements without modifying them. Like `string_length`, it reports
  `length` with the supplied bounds, not the input values.
- `int_range(["age"], age, min=0L, max=120L)` compares exact Int64 values.
- `number_range(["rating"], rating, min=1.5, max=5.0)` checks a finite
  Double without truncating fractions. Non-finite values or bounds fail;
  only finite bounds appear in the error's arguments.
- `one_of(["state"], state, ["draft", "ready"])` uses exact string equality.
  The error lists the allowed choices, not the rejected input.

All bounds are inclusive, and either bound can be omitted.

Collect failures in declaration order. Custom rules can still construct
`Violation` directly, for example for a cross-field comparison. If the list
is nonempty, a handler can respond with
`@web.Response::json(@validation.errors_to_json(errors)).status(422)`.

```mbt check
///|
test "validation example returns both failures in declaration order" {
  let title = ""
  let state = "archived"
  let errors = [
    @validation.string_length(["title"], title, min=1, max=200),
    @validation.one_of(["state"], state, ["draft", "ready"]),
  ].filter_map(issue => issue)
  let expected : @json.Json = {
    "schema_version": 1,
    "errors": [
      { "path": "/title", "code": "length", "args": { "min": 1, "max": 200 } },
      {
        "path": "/state",
        "code": "one_of",
        "args": { "allowed": ["draft", "ready"] },
      },
    ],
  }
  assert_eq(@validation.errors_to_json(errors), expected)
}
```

For a nested form, you can collect missing fields without walking each JSON
object or array by hand:

```mbt check
///|
test "check nested shipping fields" {
  let body : @json.Json = {
    "shipping": { "addresses": [{ "city": "京都" }] },
  }
  let errors = [
    @validation.required_at(["shipping", "addresses", "0", "city"], body),
    @validation.required_at(["shipping", "addresses", "0", "postal_code"], body),
  ].filter_map(issue => issue)
  assert_eq(errors.map(issue => issue.path), [
    ["shipping", "addresses", "0", "postal_code"],
  ])
}
```

When decoding into a JSON object instead of a typed DTO, collect type
mismatches alongside missing fields:

```mbt check
///|
test "report a missing age and non-string name together" {
  let body : Map[String, @json.Json] = { "name": 27 }
  let errors = [
    @validation.required(["age"], body.get("age")),
    @validation.json_type(
      ["name"],
      body.get("name"),
      expected=@validation.JsonKind::String,
    ),
  ].filter_map(issue => issue)
  assert_eq(errors.map(issue => issue.code), ["missing", "type"])
}
```

`path` is rendered as a JSON Pointer (`~` is escaped to `~0`, `/` to `~1`).
`code` is an append-only ASCII token; the initial vocabulary is `missing`,
`length`, `range`, `one_of`, `pattern`, and `cross_field`. The `json_type` rule
adds `type` with `expected` and `actual` kind names (`null`, `boolean`, `number`,
`string`, `array`, or `object`), never the input value. For exact integer
arguments, `int_range` uses JSON numbers from -2^53 through 2^53 (inclusive)
and decimal strings outside those bounds. Use `int64_arg(value)` in a custom
rule to follow the same convention without rounding. Closed object contracts
add the `unknown_property` code at the undeclared property's JSON Pointer,
with empty `args` and without echoing its value.

## Shared field rules and request validation

`JsonObjectContract::new(fields, lengths~, rules~)` accepts an optional
`rules : Map[String, JsonFieldRule]` alongside the legacy `lengths` map. Each
rule describes both validation and the generated OpenAPI/JSON Schema:
`JsonFieldRule::String(JsonStringRule::new(min?, max?, one_of?))` covers
Unicode length and exact enum membership. Repeated choices are emitted once
in the generated enum, preserving their first declaration order. Validation
and the allowed-choice error arguments retain the supplied list.
`JsonFieldRule::Integer(JsonNumberRule::new(min?, max?))`
and `JsonFieldRule::Number(...)` cover inclusive numeric bounds. The
`Integer` case always requires an integral value and emits `type: integer`;
existing `integer=true` declarations work unchanged. Use `Number` with its
default number rule if fractional values are intended. When JSON retains its number spelling, the integer rule checks the
mathematical value of that decimal token, not the rounded Double (see
[OpenAPI 3.0.4 numeric types](https://spec.openapis.org/oas/v3.0.4.html)).
For example, 2.00 and 20e-1 are integral; 2.0000000000000001 is not.
Bounds still use Double, and numbers without original text use the existing
Double integrality check. This is not arbitrary-precision range validation.
`JsonFieldRule::Array(JsonArrayRule::new(min?, max?, items?))` covers
`minItems`/`maxItems` and recursive item rules (`JsonFieldRule::Kind(kind)` for
a plain element kind); `JsonFieldRule::Kind(Array)` explicitly emits
`type: array, items: {}` for unconstrained nested arrays, matching the runtime.
`JsonFieldRule::Object(contract)` nests a full contract.
Use `JsonObjectContract::new(fields, nullable_strings=["note"])` to let
selected declared strings accept an explicit JSON `null`. Required fields
still have to be present; optional fields may be omitted. Present strings
still follow their length and enum rules, and the returned JSON retains an
explicit null so the handler can distinguish it from omission. The schema
uses OpenAPI 3.0 `nullable: true` alongside `type: string`; when a string
enum exists, it adds null to that enum. This is JSON body metadata, not
form/query/header null coercion or automatic update semantics.

Objects are open by default. Use `contract.closed()` to obtain a closed
version with the same declared fields and constraints; it rejects undeclared
properties and emits `additionalProperties: false` from the same contract.
Known field violations keep declaration order, followed by undeclared
properties in lexical order. Nested objects are closed only when their
own contracts are closed. The original open contract is unchanged.
Invalid declarations return typed errors (`JsonStringRuleError`,
`JsonNumberRuleError`, `JsonArrayRuleError`, and `JsonObjectRuleError` for
unknown/mismatched/duplicate assignments) rather than producing an unusable
schema.

`Request::validate_json(contract, require_content_type~=false)` is the opt-in
one-step request entry: it decodes the body with the route's effective JSON
limit, returns the decoded `@json.Json`, or raises a typed
`JsonValidationError::Failed`. `Service::call_or_error` maps that failure to
`Response::json(errors_to_json(errors)).status(422)`. Syntax/UTF-8 failures
stay `400`, an over-limit body stays `413`, and an explicit
`require_content_type=true` rejects a missing/wrong media type with `415`
before decoding. For a root array, object or scalar use
`Request::validate_json_rule(rule, require_content_type~=false)` with the
existing `JsonFieldRule`. The object-specific method delegates to the same
path; both retain number spellings for exact integer checks. When rendering
OpenAPI, `rule.schema()` has the same existing supported schema limits.
No global state or handler reflection is involved.

Text is not part of the record. An application that wants a sentence next to
a code passes a translator closure; returning `None` leaves the envelope
neutral, byte for byte. The machine-readable fields for the whole list are
captured before the first translation. The translator receives a separate
copy of each path and its arguments in input order. Reusing argument arrays
or objects later does not change an already rendered envelope.

For URL-encoded bodies, `JsonObjectContract::validate_form_pairs` projects
already-decoded name/value pairs before applying the contract. Its object
is usable only when the returned violations are empty. See
[Validate a URL-encoded form](../docs/EXTRACTORS.md#validate-a-url-encoded-form)
for the request-level workflow.
