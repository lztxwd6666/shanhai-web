# OpenAPI for named App routes

`named_contract_routes_document` selects named App routes and assembles
canonical paths and methods into an OpenAPI 3.0.3 document. GET, HEAD, POST, PUT, PATCH and bodyless
DELETE are supported with static and single-segment captures. Capture schemas
are required strings; catch-alls and other methods are not supported.

Supply response descriptions explicitly, and a `JsonObjectContract` and
body-presence flag for each POST, PUT or PATCH. Optionally pass
`response_contracts` keyed by operation ID and an explicitly declared status
to describe an `application/json` object response. HEAD requires an explicit named registration and accepts
response descriptions only, with no body contracts or generated fallback. The same contract can
validate JSON in application code; emitting a document does not install
validation or infer response metadata. See the
[live catalog example](../examples/openapi_fixture/README.md).

Pass `query_fields` keyed by selected GET operation ID to document explicit
string query parameters, including on templated paths. Path captures and
query parameters coexist. The caller still decodes the query and chooses
how repeated values are handled. The live catalog demonstrates the same
required `locale` descriptor in its generated document and handler.
