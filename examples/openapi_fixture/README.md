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
- `POST /catalog` shares its bounded JSON object contract with the handler,
  including optional `state` enum (`draft`/`published`), integer `priority`
  range (1–5), and `tags` array bounds/string item rule from `JsonFieldRule`.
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
Run the fixture test to send in-process requests: an accepted title
returns 201, and a title shorter than the schema allows returns 422 with
a `length` violation. The live fixture additionally checks the new enum,
integer range, and array bounds against both the emitted OpenAPI schema and
real HTTP 422 responses. A live PUT replaces an item with an enum value,
an integer at its upper bound, and an array at its maximum size. Both item
and collection GETs must return those fields. A second PUT omits them, and
both reads must confirm the fields were cleared.
The generator itself only emits the document;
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

### Aggregate selected routes by name

The [aggregate fixture](main.mbt) lists route names, explicit response
descriptions, and request contracts where needed. The builder reads the
registered methods, paths and required nonempty string captures from the named App
bindings, so GET and PATCH at the same template share one Path Item.

```sh
moon run examples/openapi_fixture --target native --frozen --deny-warn -- aggregate |
  cmp examples/openapi_fixture/catalog-aggregated-openapi.json -
```

Use this mode for selected GET, HEAD, POST, PUT, PATCH and bodyless DELETE operations with no
extra OpenAPI metadata. GET, HEAD and DELETE cannot declare a body; POST, PUT and PATCH must
supply a contract and body-presence flag. Unsupported methods and catch-all
routes are rejected. Unselected routes are not included. The builder does
not inspect handlers, infer parameter types from request decoding, or infer
response schemas. To independently check the generated OpenAPI structure,
use the schema recipe above with `catalog-aggregated-openapi.json`.

The aggregate fixture also declares one explicit header parameter for
`readItem` (`X-Catalog-Actor`, optional string); the live fixture uses the same
explicit metadata model. CI runs the pinned standard validator
(`scripts/ci/openapi_validate.py`, `openapi-spec-validator==0.7.1`) over both
checked-in documents and verifies that regenerating them matches byte for byte.
Header parameters with reserved names, duplicates, non-token names, or
non-string kinds are rejected with explicit errors instead of being omitted.

### Verify explicit catalog capabilities

The live catalog explicitly registers and documents `OPTIONS /catalog`.
The served operation has no request body and declares a bodyless 204 with
exact `Allow` and `Accept-Post` headers. The standard-library checker below
reads the actual OPTIONS response, submits JSON using the advertised media
type, then reads the created record back. Implicit OPTIONS at item paths
is not emitted as a document operation.

### Verify a shared JSON item contract and a plain-text variant

The live named item lookup keeps its default JSON object and also offers
the exact title as `text/plain`. Its generated 200 response contains both
media schemas: the JSON schema comes from the validated object contract,
while the string schema is declared explicitly. The optional
`X-Catalog-Actor` is caller-supplied display metadata echoed by JSON, not
an authenticated identity. The lookup validates it before media selection.
A lookup-only route layer adds its Vary dimension through the normal
error boundary: both 200 representations and 406 set
`Vary: Accept, X-Catalog-Actor`, while the pre-negotiation 400, 404 and
422 responses set `Vary: X-Catalog-Actor`. This tells a cache to
distinguish lookup responses by display metadata; it does not establish
a cache policy. Plain and 406 receipts are unchanged for valid display
values, but validation can affect the outcome before negotiation.
The generated operation declares the exact header schema on those statuses.
An optional typed
`include_note` Boolean coexists with the shared required string `locale`
query contract: `true` retains the note,
`false` omits it from JSON, and omitting the flag keeps the original response.
A repeated flag or an unparseable value such as `maybe` returns the documented
`400 text/plain`; it is not a `422` JSON object-contract violation.

```sh
moon build examples/openapi_fixture/live --target native --frozen --deny-warn
python3 -B examples/openapi_fixture/live/check_lookup_media.py \
  _build/native/debug/build/examples/openapi_fixture/live/live.exe
```

This Python standard-library checker reads the served document, creates a
catalog record, and verifies both representations. It checks the affected
fields, not full OpenAPI conformance.

With `jsonschema` already installed, a focused read-only check validates the
declared Header Object's schema and existing media schemas against the
same item URL with omitted display metadata and two different valid display
values. JSON echoes the respective value, while plain-text 200 and
406 for an unoffered media type keep their exact bodies. The checker also
verifies the existing lookup validation and flag errors, a missing item,
and that the separate collection GET and explicit HEAD remain unchanged:

```sh
python3 -B examples/openapi_fixture/live/check_lookup_media.py \
  _build/native/debug/build/examples/openapi_fixture/live/live.exe --vary-contract-only
```

This checks the emitted schemas against the actual headers and bodies; it is
not a replacement for whole-document OpenAPI validation.

### Verify against a live loopback service

The native-only [live fixture](live/main.mbt) builds one app for both document
emission and listening. With the dated OpenAPI schema saved locally and
`jsonschema` and `openapi-spec-validator==0.7.1` already installed, run:

```sh
moon build examples/openapi_fixture/live --target native --frozen --deny-warn
python3 -B examples/openapi_fixture/live/check.py --standard \
  _build/native/debug/build/examples/openapi_fixture/live/live.exe \
  /path/to/openapi-3.0-schema.json
```

In serve mode, `GET /openapi.json` returns the same catalog document as
the no-argument command, without the command's trailing newline. It uses a
single-entry [resource pack](../../resource/README.mbt.md), which supplies a
strong ETag for the exact bytes. Save the ETag and send it as `If-None-Match`
to revalidate without downloading the unchanged document. The docs endpoint
itself is intentionally not part of the catalog specification.

The verifier checks the emitted document against the dated structural schema,
then fetches the live endpoint over loopback and checks its media type, exact
bytes, and an empty 304 with the same ETag on a second request. With `--standard` it passes the HTTP response to the same pinned
validator used for the checked-in documents. It also tests the catalog's HTTP
responses against that document. Omit `--standard` to run the structural and
live checks without the pinned validator. Before any mutations, the verifier
sends `OPTIONS` to the collection and seeded item, requires `204`, and compares
each `Allow` header with the emitted Path Item's methods plus the router's
automatic `OPTIONS` and implicit `HEAD` for GET. This parity applies to the
catalog fixture, where the selected operations deliberately cover both paths;
other documents can select only a subset of an App's operations.

Before emitting a document, this fixture checks operation IDs, methods and
canonical path keys against the App's named route inventory. The lookup is
registered as `/catal%6Fg/{item}`; the document and live client both use
`/catalog/{item}`. The PUT handler registers `/catalog/{record}` and reads
`record`; its documented capture is still `item` because the lookup was
selected first. The lookup-media checker replaces the seeded item over PUT
and reads it back over GET on one connection. The live verifier compares the emitted parameter schema
with a real GET: the seeded `oak` is a valid item name, but the composite identifier `paper/wood`
cannot be a single parameter, even when its slash is percent-encoded. A
literal `paper%2Fwood` is valid and reaches the handler, which returns 404
because it has no such item. The schema also excludes empty strings, dot segments, backslashes, ASCII control
characters and DEL. Unicode names and a literal percent sign remain allowed.
This checks named routes only and does not infer handler contracts.

The fixture's POST, PATCH, and PUT handlers explicitly require the
`application/json` media type. The verifier sends JSON with
`Application/JSON; charset=utf-8` and checks that the same valid payload
labeled `text/plain` gets a documented 415. These entries declare a
`text/plain` string response; the verifier checks the actual media type and
message against that schema. The policy belongs to the handlers; emitting a JSON
`requestBody` does not enforce it at runtime.
The live batch handler passes its complete root array rule directly to
`req.validate_json_rule_stream` and uses that same rule to generate its media
schema. The standard-library check above verifies fixed-length and chunked
batch imports with exact receipts and collection readback, including a UTF-8
character split across chunks. The object write handlers use `req.validate_json` (the compatible
object wrapper). The checker's `--root-contract-only` mode verifies ordinary
object and array writes, the served contract and exact persisted readback;
combine it with `--standard` for the independent OpenAPI validator.
The state choice list intentionally contains an overlapping `draft` option:
the checker verifies ordinary draft and published writes and readback, then
checks the emitted request, response and batch/item/list schemas against the
installed Draft 4 metaschema. Each state enum contains only the two distinct
choices in declaration order. This is a check of the shared Schema Objects,
not a substitute for whole-document conformance.

All three JSON write routes document and exercise 400 for an empty body sent as
`application/json`. The 400 response also declares a `text/plain` string,
verified against the actual decoding error message. This is distinct from
422 for a well-formed object that violates the contract.

The catalog's three JSON object writes, streamed JSON batch import, and
URL-encoded form create use an explicit 4096-byte request-body cap. The four
JSON routes additionally cap JSON decoding at 2048 bytes. These are small
example-specific limits, not changes to the framework defaults. All five
operations explicitly document `413 text/plain` with a string response schema.
A normal, schema-valid JSON document padded with whitespace to 2049 bytes is
rejected by JSON extraction; at 4097 bytes, it is rejected by the transport.
A valid form at 4097 bytes is likewise rejected by the transport. The loopback
checker checks both actual response messages against the served response schema,
verifies that no catalog entries were created or modified, and confirms an
exactly 2048-byte nonmutating PATCH preview still succeeds. Run just this
check with local `jsonschema` installed (no downloaded structural schema
required for this subset):

```sh
moon build examples/openapi_fixture/live --target native --frozen --deny-warn
python3 -B examples/openapi_fixture/live/check.py --body-limit-only \
  _build/native/debug/build/examples/openapi_fixture/live/live.exe
```

This subset validates the actual body contracts, not whole-document OpenAPI
conformance. The full loopback checker above also runs this boundary test.
Byte caps are enforced by the server/extractor, not inferred or encoded as a
JSON string-length constraint in OpenAPI.

The live integer priority rule accepts mathematically integral 2.00 and
20e-1, but rejects the exact fractional value 2.0000000000000001.
The independent verifier uses Python Decimal for these tokens, checks the
existing type violation and confirms the rejected write does not change
the previous item. Numeric range bounds still use Double.

The live POST and PUT both return 422 when well-formed JSON omits the
required title. A note-only request is valid for partial PATCH, but not for
full PUT replacement. After rejecting the PUT, a collection read confirms
that the existing title and absent note are unchanged.
The same explicit 422 JSON schema documents the POST, GET, PATCH and PUT
validation responses: `schema_version` is integer 1, and each error requires
a JSON Pointer `path`, a string `code`, and an `args` object whose keys vary
by error. `message` is an optional string for translated diagnostics. The
verifier checks real POST, GET, PATCH and PUT errors against that document.

The successful POST omits the optional catalog note, while a partial PATCH sends
`🌿ok`, three Unicode scalar values, along with a valid state, priority and tags. Both write contracts limit a supplied
note to two or three scalar values. The
verifier checks that the request and success response schemas retain that limit.

The script validates the emitted document, starts its own IPv4 loopback
listener, and checks POST/GET/PATCH statuses and JSON payloads with Python's
independent HTTP client. It validates those live response bodies against explicit per-status JSON
object schemas emitted from the same contracts used by the example. No
handler response schema is inferred. It stops the fixture after
the check and does not use a remote server.

For PATCH, the independent schema validator accepts a three-scalar optional
note (`🌿ok`) and rejects a four-scalar note (`🌿oak`). The live handler accepts
the first with 200 and returns the documented JSON 422 for the second, with
a `/note` length violation and the declared bounds. The response schema
describes the envelope, not the individual error fields.

On the live lookup, `X-Catalog-Actor` is optional. A shared header contract
limits a supplied value to 2–24 Unicode scalar values; the document and
handler use that same rule. When supplied it appears
as the optional `actor` string in the 200 JSON response; when omitted the
response has no `actor` field. The verifier sends a lower-case header name to
exercise case-insensitive lookup. A one-character header returns the
documented JSON 422 with a length violation. This is caller-supplied display data, not an
authenticated identity.

The live GET uses `/catalog/oak?locale=e%6E` to verify the decoded value
`en`. The same query contract emits a required string with `minLength: 1`
and validates the decoded query pairs in the handler. Omission reports a
missing field, an empty value reports a length violation, and repeating
`locale` reports `duplicate_field` instead of silently choosing the first
value. These use the documented 422 response envelope; a header violation
can appear alongside the locale issue.

The live fixture also explicitly registers and selects HEAD for the item
template. An existing item returns the explicit route's 202 and a deleted item
returns 404. The verifier checks the representation length and absence of
body bytes on the wire for both. HEAD has response descriptions only; a GET
fallback does not generate an OpenAPI HEAD operation.

The same seeded in-memory item is used for lookup, PATCH and deletion. The
verifier gets and patches it (both 200), deletes it (204), then retries lookup, PATCH, PUT and DELETE. Their 404 responses declare a
`text/plain` string; the verifier checks the live media type and body against
each operation's emitted schema. The HEAD 404 still declares no content. PATCH checks that the item exists before validating
the body. PATCH updates the supplied title, note, state, priority or tags in
memory and returns the full record. A note-only update keeps the title, and
a title-only update keeps the note. All PATCH fields are optional in the
request schema; the successful response still requires a title. An empty
PATCH object is a no-op. The optional note alone is nullable on this PATCH:
omitting it leaves the note unchanged, a string replaces it, and explicit
`"note": null` clears it. The request schema advertises `nullable: true`
alongside the same string length limits. POST, PUT and response contracts
still use non-nullable strings. The standard-library catalog checker
above verifies the served schema and both item and collection readback
after omission and clearing. No general JSON Merge Patch behavior is implied.
POST, PUT and PATCH use closed object contracts to reject misspelled or
undeclared property names rather than silently discarding them. The emitted
request schemas declare `additionalProperties: false`; the independent live
verifier sends an ordinary `titel` typo to all three write routes, checks
the documented 422 `unknown_property` at `/titel`, and verifies unchanged
collection state. The verifier checks that
a rejected note leaves the record unchanged. This is a fixture-specific
partial update, not JSON Merge Patch. The independent live verifier checks
that a typed PATCH applies state, integer priority and tags, and a subsequent
title-only PATCH preserves those fields in both item and collection reads.
The collection GET and POST share the `/catalog` Path Item. GET lists the
current in-memory records in item-ID order. The fixture attaches a JSON
array response explicitly, using the same item contract it checks while
serving the list. The independent verifier checks the list before and after
creation, after PATCH changes an item, and after deletion.

POST instead creates a new record in memory and returns a relative
`Location` generated from the named lookup route. The verifier uses that
path with the lookup's required `locale` query parameter. Its successful
request includes `state: "published"`, `priority: 5`, two string tags and
two nested groups (including an empty group),
including `"été"`. The client verifies exact values in the 201 response,
the item GET and the collection GET. It also checks that all three emitted
response schemas keep those same rules from the request contract.
The fixture adds a structured `Location` response header schema to the
generated 201 response (`string`, `uri-reference`) and checks the live
header against that declaration. It does not add the header to error
responses or infer it from the handler. A second successful POST must return
a distinct location; the verifier follows both URLs and checks both records
against the item and collection contracts.
Created items are lost when the fixture stops.

A separately named PUT replaces the seeded item's in-memory record using the
same JSON body contract. GET observes the new title and note, then observes
the note's removal when a second replacement omits it. The GET response schema
keeps the same two-to-three Unicode scalar bound as the write contracts,
while allowing the note to be absent. PUT does not recreate
a deleted item and does not persist data across process restarts.

The fixture also documents a bodyless DELETE for a seeded in-memory item.
Its OpenAPI 204 response declares a [Link Object](https://spec.openapis.org/oas/v3.0.3#link-object)
named `listRemainingItems` pointing to `listItems`. The loopback checker resolves
it to the documented GET and uses that operation's response schema to verify the
remaining collection. The link is documentation: the DELETE still returns
204 without a body or redirect, and repeating it returns the declared 404.
The verifier also deletes both created records at their returned locations.
After the last deletion, the linked GET still returns HTTP 200 with the
schema-valid JSON array `[]`, not 204 or 404.

The live catalog's optional groups field is a bounded outer array whose
items may be arbitrary arrays. Its emitted item schema contains both
`type: array` and the required unconstrained `items: {}`. The ordinary POST
and Location follow-up verify exact nested arrays in the shared schema and
actual stored response.

The live create/readback also uses an optional `contributors` array. A
supplied array contains one or two closed objects with a required string
`name` and optional `role` (`editor` or `author`). The same nested contract
validates the request and describes the emitted response, including catalog
list and item readback; no handler reflection is needed.

The live PATCH also accepts optional `?mode=validate`. It checks the same
JSON body and returns the prospective complete item without storing it.
The checker verifies both declared schemas and confirms the stored
collection is unchanged; PATCH without the query parameter still applies.

The live catalog also accepts `POST /catalog/batch/import`: a local
`#/components/schemas/CatalogImport` reference describes one required
JSON array of 1–4 catalog objects. A shared `JsonArrayRule` renders its
schema and validates the full batch before creating any item. The named
media builder declares the `201 text/plain` receipt, and the independent
checker validates both bodies against the served document and reads the
two created items back from the collection.

The live fixture audits the final App against the emitted document before
printing or serving it. The catalog collection has two route names but is
documented once; the serving route `GET /openapi.json` is registered on that
same App and deliberately excluded by method and original pattern.

`POST /catalog/form/create` documents and validates the same closed form
contract. Submit one title and one or two repeated `tags` pairs as
`application/x-www-form-urlencoded`. The loopback checker submits two
ordinary forms and confirms UTF-8 decoding, tag order, the array shape
for one tag, and persisted collection readback.

`POST /catalog/attachments` accepts a multipart form with one UTF-8
`title` and one binary `file`. The text title uses a shared validation
contract; the file part is separately declared as OpenAPI `format: binary`
and kept as bytes. The sample caps the whole request body at 8 KiB
(including multipart framing) and each part at 4 KiB. It keeps one
attachment in memory for the life of the fixture. The supplied filename
is not a storage path or key.

The first upload returns 201 and a `Location` for the download; a later
upload replaces the slot and returns 200. The loopback checker sends
real multipart requests, reads back the exact bytes from the download
route, and reads the stored UTF-8 title from the separate metadata route.


The fixture also declares and serves `POST /catalog/{item}/capitalize` as
an explicit bodyless command. It declares a bodyless 204 after updating the
stored title and separately declares `404 text/plain` with a string schema
when the target item does not exist. Sending a bodyless POST to the absent
`cedar` item returns `Item not found` and leaves the seeded Oak collection
unchanged; a POST to Oak then returns an empty 204 and the independent item
and collection GETs confirm the capitalized title. With local `jsonschema`
installed, run just this served-response contract check:

```sh
python3 -B examples/openapi_fixture/live/check.py --bodyless-only \
  _build/native/debug/build/examples/openapi_fixture/live/live.exe
```

This focused subset validates the actual 404 and persisted success response
against their emitted schemas; it does not validate the entire OpenAPI
document without the optional structural schema or `--standard` validator.
The full loopback checker also verifies the nonmutating 404 before its
other operations.


The live list operation also accepts a repeated title filter, for example
`GET /catalog?title=Oak&title=Pine`. Its shared array rule declares one to
three strings using OpenAPI form/explode query serialization, and the
independent checker verifies only the selected items are returned.


The catalog DELETE declares a response link to the collection with the
canonical builder. Run the live checker with `--links-only` to verify the
bodyless 204 and follow the document's link to the updated collection.


The list filter and PATCH preview call `Request::validate_query` with
the declared query contracts. The live checker verifies both repeated
selection and a prospective PATCH result that leaves the stored item
unchanged.
