# Explicit OpenAPI document fixture

From the repository root:

```sh
moon run examples/openapi_fixture --target native --frozen --deny-warn |
  cmp examples/openapi_fixture/catalog-openapi.json -
```

The executable emits an OpenAPI 3.0.3 document for a named static GET and POST.
The GET declares a query parameter and JSON response shape. The POST handler
and the document generator use the same bounded JSON object contract.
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

The document builders used above select static routes. For a single named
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
