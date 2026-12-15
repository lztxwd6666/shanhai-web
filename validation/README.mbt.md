///|
# shanhai/validation

Import `shanhai/shanhai/validation` to check a decoded request body with
pure functions.

- **`Violation`** — one rejection: the `path` of the offending value (unescaped
  RFC 6901 tokens, `[]` for the root), a stable `code`, and the `args` that
  explain it.
- **`errors_to_json`** — renders a list of violations into the versioned
  envelope a handler returns as `422`.

Each rule returns `Some(violation)` on failure and `None` on success:

- `required(["age"], body.get("age"))` checks presence, not truthiness.
  A JSON null is present. Decode into a typed DTO to enforce the field type.
- `string_length(["name"], name, min=1, max=20)` counts Unicode code points,
  not bytes or UTF-16 units. It does not trim or normalize the input.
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

`path` is rendered as a JSON Pointer (`~` is escaped to `~0`, `/` to `~1`).
`code` is an append-only ASCII token; the initial vocabulary is `missing`,
`length`, `range`, `one_of`, `pattern`, and `cross_field`. For exact integer
arguments, `int_range` uses JSON numbers from -2^53 through 2^53 (inclusive)
and decimal strings outside those bounds. Use `int64_arg(value)` in a custom
rule to follow the same convention without rounding.

Text is not part of the record. An application that wants a sentence next to
a code passes a translator closure; returning `None` leaves the envelope
neutral, byte for byte. The translator receives a separate copy of the path
and arguments, so only its return value affects the response. Reusing
argument arrays or objects later does not change an already rendered envelope.
