# Explicit OpenAPI document fixture

From the repository root:

```sh
moon run examples/openapi_fixture --target native --frozen --deny-warn |
  cmp examples/openapi_fixture/catalog-openapi.json -
```

The executable emits an OpenAPI 3.0.3 document for a named static GET and POST.
It registers placeholder handlers but does not call them, open a listener, or
access the network. The GET declares a query parameter and JSON response
shape. The POST shares its bounded object declaration with validation of two
decoded sample values.

The checked-in JSON is a regression fixture, not a conformance certificate.
It can be passed to an independently provisioned OpenAPI 3.0.3 validator
without making that validator a Shanhai dependency.
