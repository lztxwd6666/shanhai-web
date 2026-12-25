# OpenAPI for named App routes

`named_route_document` is the default aggregate builder. It selects named App routes and assembles
canonical paths and methods into an OpenAPI 3.0.3 document. GET, HEAD, POST, PUT, PATCH, bodyless DELETE, and explicitly named
OPTIONS are supported with static and single-segment captures. Capture schemas
describe decoded values, not raw URL spelling. An ordinary capture must be a
nonempty single segment: not exactly `.` or `..`, and no slash, backslash,
ASCII control or DEL. Thus a decoded `part/blue` is not one parameter; a
literal string `%2F` is allowed and serializes as `%252F`. The narrower
ASCII digit and word captures retain their own patterns. Catch-alls and
other methods are not supported.

When GET and PUT register the same template hierarchy with different local
capture names, they share one Path Item. For example, select GET
`/catalog/{item}` before PUT `/catalog/{record}` to document both under
`/catalog/{item}`. Each operation retains its own path constraints, and
query/header names are not remapped. **Selection order** chooses the public
names, not registration order. Equivalent templates still cannot contribute
two operations for the same method. The legacy mixed builder is unchanged.

Bare nested array kinds retain the required empty `items` schema without
restricting their contents; the same shared field rule validates runtime arrays.

Use `JsonObjectContract::closed` for explicit unknown-property rejection
shared with the generated `additionalProperties: false` schema. The default
contract remains open; the generator does not add this policy independently.

Supply response descriptions explicitly, and a `JsonObjectContract` and
body-presence flag for each POST, PUT or PATCH. Optionally pass
`response_contracts` keyed by operation ID and an explicitly declared status
to describe an `application/json` object response. HEAD requires an explicit named registration and has
no request or response body, and no generated fallback. A named OPTIONS
operation also takes no request-body declaration, but can declare response
headers. A 204 OPTIONS response cannot declare response content. This does
not document synthesized OPTIONS or change CORS handling. The same contract can
validate JSON in application code; emitting a document does not install
validation or infer response metadata. See the
[live catalog example](../examples/openapi_fixture/README.md).

Pass `query_fields` keyed by selected GET operation ID to document explicit
string or Boolean query parameters, including on templated paths. For
example, declare an optional Boolean field for `?include_note=true` or
`?include_note=false`; the handler can decode it with `Request::query_typed`. Path captures and
query parameters coexist. The caller still decodes the query and chooses
how repeated values are handled. Use `query_contracts` instead to carry string property constraints such as
length or enum from a `JsonObjectContract` into the parameter schemas.
An explicit array rule with string items emits `style: form` and
`explode: true`, so callers can send repeated names such as
`?title=Oak&title=Pine`. Use `Request::validate_query(contract)` to decode and validate the same
contract at runtime without reconstructing a JSON object in the handler. Shared query contracts still project only strings and arrays of strings;
header contracts remain string-only. Explicit Boolean declarations may
coexist with disjoint shared query properties without changing their decoding.
Unlike the GET-only `query_fields`, query contracts work on any supported
named operation, including writes that also document a JSON request body.
Object-level rules for unknown keys are not represented in the parameter list. Nullable string declarations are supported in JSON schemas, not projected into query or header parameters.
A name may not be declared in both sources for one operation. The live
catalog shares one nonempty `locale` contract between docs and the handler.


## Header parameters and validation

Pass `header_contracts` to reuse string property constraints from a
`JsonObjectContract` in an operation's header schemas. Header names still
use case-insensitive duplicate checks, including across `header_fields`.
The application reads header values and validates them explicitly; the
document does not express object-level rules for undeclared headers.


`named_contract_routes_document` and `named_mixed_operation_document` accept
optional `header_fields~ : Map[String, Array[@validation.JsonField]]` keyed by
selected operation ID. Only explicit string header fields are accepted; names
must be RFC tokens, duplicates are checked case-insensitively, and the
OpenAPI-reserved names `Accept`, `Content-Type`, and `Authorization` are
rejected rather than silently ignored. Header parameters coexist with path
captures and query parameters on the same operation. Unsupported or unknown
operation metadata raises an explicit error; no handler is called or
introspected.

The generator and fixtures use the same explicit metadata source as
`validation` (`JsonField`/`JsonObjectContract`/`JsonFieldRule`), including
string `enum`/length, numeric `minimum`/`maximum`, array
`minItems`/`maxItems`/`items`, nested object/array constraints, and the
versioned `{schema_version, errors}` error envelope for validation responses.
`Request::validate_json(contract, require_content_type~=false)` is the opt-in
runtime entry that maps violations to that envelope. The
checked-in documents under `examples/openapi_fixture/` are validated by the
pinned standard validator job (`scripts/ci/openapi_validate.py` with
`openapi-spec-validator==0.7.1`) in CI, in addition to the independent
structural check and live loopback fixture.

## Explicit bodyless mutation commands

Use `bodyless_operations=Set(["operationId"])` on `named_route_document`
for a selected POST, PUT, or PATCH that takes no request body. Its named
declaration must have `body: None` and cannot supply explicit request media.
The document omits `requestBody`; path parameters, declared statuses and
response metadata still work normally. Without this opt-in, missing body
metadata remains an error for these methods. The builder does not enforce
whether the live handler reads or accepts a body. A bodyless request does
not require every response to be bodyless: the live catalog's command has an
empty 204 success and a separately declared plain-text 404 when the item is
missing, both verified over HTTP.

## Reusable schema components

Pass `schema_components=Map([("CatalogImport", schema)])` to
`named_route_document`, then reference `#/components/schemas/CatalogImport`
from an explicit media declaration. Component keys use letters, digits,
periods, hyphens, or underscores, and values are JSON objects. An empty map
omits `components`. The builder does not dereference schemas or validate the
whole document; use an independent validator before publishing it.

## Explicit request and response media

Pass `media~` to `named_route_document` when an operation takes a JSON array
or declares a response such as `text/plain`. Pass one
`Map[String, NamedOperationMedia]` keyed by selected operation ID. In each
entry, the optional `request` tuple contains the media-to-schema map and
the body-required flag; set the route declaration's object `body` to
`None` when supplying media this way. `responses` maps declared statuses
to media-to-schema maps without replacing statuses or descriptions.
A shared `response_contracts` JSON object and a separate media type can
describe the same status (for example, `application/json` and
`text/plain` at 200). Re-declaring the same media entry still raises
`ResponseContentAlreadyDeclared`: type tokens compare case-insensitively,
while parameter text retains its original spelling and case.

Each media value is a caller-supplied OpenAPI 3.0 Schema Object or
Reference Object. The builder checks declaration placement, not full
media syntax, schema conformance, or what the handler accepts and emits.
HEAD and bodyless statuses still reject content.
The [live catalog](../examples/openapi_fixture/README.md) uses one
`JsonArrayRule` for its batch request schema and runtime validation, and
declares its plain-text creation receipt through this same builder.
The same catalog declares an `application/x-www-form-urlencoded` object
schema from the contract used by `Request::validate_form`; its repeated
string values and singleton arrays are independently created and read back.

Declare `413` explicitly when a request can exceed the route or extractor
byte cap; use response media metadata for the actual error representation.
The catalog declares a `text/plain` string and verifies both JSON-decoding
and transport limit failures with schema-valid requests just above its
example-specific byte caps. Object and array constraints are not a substitute
for request-byte limits, and the builder does not infer error responses.

## Auditing route coverage

After building a document, call `audit_named_route_document(app, document)`
with the final App you will serve. The audit matches registered method and
original pattern through each operation's named binding, then checks the
documented verb and canonical path. Different handler-local capture names
count only when the same Path Item has an operation matching a registered
canonical path exactly; an arbitrary renamed template does not count.
Multiple names for one registration
do not create additional coverage obligations. An unnamed registration is
still reported unless intentionally omitted.

Pass `excluded=[("GET", "/openapi.json")]` to account for an intentionally
undocumented utility route. Exclusions use uppercase HTTP methods and
the original registration pattern, not an operation ID or canonical path.
An empty result or one containing only `Excluded` entries means the audit
found no gaps; unmatched, unsupported, or ambiguous routes and stale
exclusions need attention. This checks coverage, not document validity,
request matching, or handler behavior. Implicit HEAD and OPTIONS are not
counted; explicitly registered methods are.


## Declaring response headers

Pass `response_headers~` to `named_route_document` as a map keyed by selected
operation ID, then exact declared response status, then header name. Values
are explicit OpenAPI Header Objects or References. For example, the live
catalog declares `Location` on its create operation's 201 response with a
string `uri-reference` schema. It verifies the actual header and follows the
returned path. The negotiated lookup also declares its actual
`Vary: Accept, X-Catalog-Actor` header for 200 and 406 and
`Vary: X-Catalog-Actor` for pre-negotiation 400, 404 and 422 responses.
The display metadata changes the JSON and validation outcomes. These
headers are independently checked against the served [header and media schemas](../examples/openapi_fixture/README.md#verify-a-shared-json-item-contract-and-a-plain-text-variant).
Status descriptions and media schemas remain intact; headers
can also be declared on responses without content. Names are case-insensitively
unique, and `Content-Type` belongs in the response media declaration.
The builder does not set runtime response headers or validate full Header
Object semantics.

Existing calls to `named_contract_routes_document` and
`named_contract_media_document` keep their signatures and behavior. When adding
response headers, use `named_route_document` and pass any existing media map
as the labeled `media~` argument.


## Linking to a selected operation

Pass `response_links` to `named_route_document`, keyed by selected
operation ID, declared response status, and link name. Each
`NamedResponseLink` names another selected local operation and can carry a
description. The builder checks both operation IDs and the exact response
status, including bodyless responses. It does not derive parameters, add
runtime expressions, send a second request, or generate a Location header.
