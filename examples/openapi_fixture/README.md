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
