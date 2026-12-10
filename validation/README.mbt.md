///|
# shanhai/validation

Value validation for a request body, as pure functions.

- **`Violation`** — one rejection: the `path` of the offending value (unescaped
  RFC 6901 tokens, `[]` for the root), a stable `code`, and the `args` that
  explain it.
- **`errors_to_json`** — renders a list of violations into the versioned
  envelope a handler returns as `422`.

A rule is a plain function that returns `Some(violation)` or `None`.
`Array::filter_map` already returns every failure in declaration order, so
the package does not wrap it:

```moonbit nocheck
let rules : Array[(Map[String, @json.Json]) -> Violation?] = [ … ]
let errors = rules.filter_map(fn(rule) { rule(body) })
```

A handler answers with the envelope and nothing else:

```moonbit nocheck
@web.Response::json(@validation.errors_to_json(errors)).status(422)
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
neutral, byte for byte.
