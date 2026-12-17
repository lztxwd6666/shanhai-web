# Explicit OpenAPI document fixture

From the repository root:

```sh
moon run examples/openapi_fixture --target native --frozen --deny-warn |
  cmp examples/openapi_fixture/catalog-openapi.json -
```

The [executable](main.mbt) calls `named_mixed_operation_document` with
explicit lists for static GET metadata, POST body contracts, dynamic GET
metadata, and dynamic PATCH contracts. It emits one OpenAPI 3.0.3 document for the selected paths:

- `GET /catalog` declares a query parameter and JSON response shape.
- `POST /catalog` shares its bounded JSON object contract with the handler.
- `GET /catalog/{item}` declares its required string capture and a response
  description. It does not infer the response body from the handler.
- `PATCH /catalog/{item}` shares that Path Item with GET and explicitly
  declares its capture, body contract and responses. The dynamic body
  option supports PATCH only.

The example also passes `response_fields` to add JSON object schemas to the
declared POST 201 and PATCH 200 responses. Keys are operation ID and exact
status. The existing descriptions stay intact, and 422 remains description-only.
The builder rejects unknown operation IDs, undeclared statuses, bodyless
statuses, and attempts to replace already-declared response content.
Invalid operation IDs, statuses missing from the operation, and duplicate
content report `NamedMixedResponseError`; content on a bodyless status
reports `NamedJsonResponseError`.

`GET /catalog/items` returns a JSON array. Its explicit `response_array_items`
entry reuses the catalog object contract as the `items` schema for status
200. This documents the item shape and length constraints, not the number
of items. Object and array declarations cannot target the same response.

`POST /catalog/import` demonstrates the existing nested request fragment
separately. The request body is required, but its `details` object may be
omitted. If present, it must contain a numeric `edition`. The handler and
documentation use the same `JsonObjectProperty`. The fixture explicitly
adds response descriptions and inserts the operation into an unused path;
the fragment does not do either automatically. The example returns accepted
JSON, but the response shape is not inferred or declared.

Only the listed operations are emitted. The builder does not infer
other metadata, merge component schemas, or support catch-all parameters.
Run the fixture test to send two in-process requests: an accepted title
returns 201, and a title shorter than the schema allows returns 422 with
a `length` violation. The generator itself only emits the document;
neither path opens a listener.

```sh
moon test examples/openapi_fixture --target native --frozen --deny-warn
```

The checked-in JSON is a regression fixture, not a conformance certificate.
It can be passed to an independently provisioned OpenAPI 3.0.3 validator
without making that validator a Shanhai dependency.

### Independently check the document structure

If Python already has `jsonschema`, validate with the [OpenAPI Initiative's
dated OpenAPI 3.0 schema](https://spec.openapis.org/oas/3.0/schema/2024-10-18.html).
Save the schema locally first; the check itself does not need a network
connection or a server. From the repository root:

```sh
python3 - /path/to/openapi-3.0-schema.json examples/openapi_fixture/catalog-openapi.json <<'PY'
import json
import sys

from jsonschema import Draft4Validator

with open(sys.argv[1], encoding="utf-8") as schema_file:
    schema = json.load(schema_file)
with open(sys.argv[2], encoding="utf-8") as document_file:
    document = json.load(document_file)
Draft4Validator(schema).validate(document)
print("OpenAPI 3.0 document structure passed")
PY
```

A successful check verifies the document's structure against that schema.
It does not test every OpenAPI rule or whether responses match their
documented shapes. Use the byte comparison above to tie the checked-in JSON
to current generator output and the fixture test to check handler behavior.

### Document a templated GET path

To document a dynamic GET separately from the mixed builder, for a single named
GET such as `/catalog/{item}`, use
[`named_dynamic_get_paths`](../../openapi/named_dynamic_get.mbt) and place its
result directly under `paths` in an OpenAPI document you assemble:

```moonbit
let app = @web.App::new()
  .try_get("/catalog/{item}", req => {
    @web.Response::text(req.param("item").unwrap_or(""))
  })
  .name_route("readItem", @http.Get, "/catalog/{item}")
let paths = @openapi.named_dynamic_get_paths(
  app,
  "readItem",
  [{ name: "item", kind: String, required: true, }],
  [{ status: 200, description: "Catalog item", }],
)
let document : Json = {
  "openapi": "3.0.3",
  "info": { "title": "Catalog lookup", "version": "1" },
  "paths": paths,
}
```

The fragment supplies the matching `in: path` parameter and required string
schema. Declare each capture explicitly; a catch-all is not supported.
The helper returns a single Paths fragment, not a complete document, and
does not merge it into the static fixture above. The fragment describes the
route without invoking its handler or inferring a response schema.
See the [checked example](dynamic_paths_wbtest.mbt) for the emitted shape.
