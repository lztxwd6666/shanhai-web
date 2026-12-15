///|
# shanhai/validation

Value validation for a request body, as pure functions.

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
  Both range rules use inclusive bounds; either bound can be omitted.
- `one_of(["state"], state, ["draft", "ready"])` uses exact string equality.
  The error lists the allowed choices, not the rejected input.

Collect failures in declaration order. Custom rules can still construct
`Violation` directly, for example for a cross-field comparison.

```moonbit nocheck
let errors = [
  @validation.string_length(["title"], task.title, min=1, max=200),
  @validation.one_of(["state"], task.state, ["draft", "ready"]),
].filter_map(error => error)
if !errors.is_empty() {
  return @web.Response::json(@validation.errors_to_json(errors)).status(422)
}
```

The envelope is versioned, so a client can parse it without guessing:

```json
{"schema_version":1,"errors":[{"path":"/age","code":"missing","args":{}}]}
```

`path` is rendered as a JSON Pointer (`~` is escaped to `~0`, `/` to `~1`).
`code` is an append-only ASCII token; the initial vocabulary is `missing`,
`length`, `range`, `one_of`, `pattern`, and `cross_field`. Numbers in `args`
are ordinary JSON numbers up to 2^53; a larger exact integer is a decimal
string.

Text is not part of the record. An application that wants a sentence next to
a code passes a translator closure; returning `None` leaves the envelope
neutral, byte for byte. The translator receives a separate copy of the path
and arguments, so only its return value affects the response. Reusing
argument arrays or objects later does not change an already rendered envelope.
