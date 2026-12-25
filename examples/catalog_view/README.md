# Catalog view

The native catalog sample renders a template layout with a shared escaped
product card. `/catalog` and `/catalog/specials` always return HTML.
`GET /catalog/preview` demonstrates two representations on one route:

- No `Accept` header: rendered HTML, the first offer.
- `Accept: text/html;q=0.2, text/plain;q=0.9`: the plain-text summary.
- `Accept: image/png`: 406 with a short plain-text diagnostic.

All three preview responses set `Vary: Accept`. The offers select handlers;
each handler supplies its actual `Content-Type`. This example does not
negotiate media parameters.

`GET /catalog/receipt?edition=autumn` demonstrates why negotiated error
responses need the same cache key. The HTML preview exists (200), while
the plain-text receipt handler raises a typed 404 because only the
`spring` edition has a receipt. The framework's normal error boundary
preserves the 404 status and text and merges `Vary: Accept`, just like the
HTML 200, available spring receipt, and unsupported-media 406. An unrelated
404 does not inherit that metadata. After building, verify these exact
outcomes over ordinary local HTTP/1.1:

```sh
python3 -B examples/catalog_view/check.py --receipt-only \
  _build/native/debug/build/examples/catalog_view/catalog_view.exe
```

Open `/catalog/search` for a server-rendered GET search form. The handler
reads the decoded `q` query field, filters the same in-memory titles using a
case-sensitive substring match, and composes the existing layout and cards
per request. An empty query shows all titles. A nonempty query with no match
displays an explicit empty state. `Piece::Value` escapes both the redisplayed
query in the quoted input attribute and the catalog title in HTML text.
This uses ordinary MoonBit conditions and list operations, not a template
language.

To verify just the search workflow after building, pass `--search-only` to
the checker below. It checks a normal UTF-8 form query for `Café & Tea`,
the resulting escaped card and decoded input value, as well as the all-title
and empty-result pages.

Open `/catalog/compare` for a URL-encoded form with two `item` selectors.
The POST validates two known titles and redirects with `303 See Other` to a
GET result URL that preserves both values and their order. The result can be
bookmarked or refreshed without resubmitting the POST. The 1024-byte form
limit still applies. This comparison is read-only and has no login or
CSRF flow. The independent `--compare-only` check submits the actual form
in reverse catalog order, follows the relative Location, and repeats the GET
to verify the same escaped HTML.

The sample also opts into `App::with_trailing_slash_redirect()`. For example,
`GET /catalog/summary/?edition=summer%20guide` returns 308 with the relative
`Location: /catalog/summary?edition=summer%20guide`. Following it returns
`Catalog edition: summer guide`. The same redirect to a HEAD request sends
no response body. The option only redirects eligible static route misses.

The link on `/catalog/browse` uses the named catch-all route for shelf items.
Pass decoded path segments to `url_for_with_tail`, not an already-escaped
path. The complete URL returned by the router is passed through
`safe_url_href`, which preserves its existing percent escapes, before HTML
escaping. The independent client follows the HTML link and checks the decoded
section `new books` and item tail `été/Volume 1` at the destination.
The same page links to `/catalog/items/0042` and `/catalog/items/oak_2`
through the named decimal and word routes. They share a prefix, so the
decimal route is registered first: the word class also accepts digits.
The checker follows both reversed links and verifies the distinct views
and exact captures, including the decimal ID's leading zeros. The literal
sibling `/catalog/items/new` still serves its own page.

The preview tags its HTML and plain-text representations separately. Its
HTML tag is the localized opaque value `"catalog-html-書架-v1"`, encoded as
UTF-8 on the wire. The loopback verifier observes one full HTML GET and
returns the exact tag bytes for matching conditional GET and HEAD with
bodyless 304, then checks the unchanged full GET. The plain-text variant's
ASCII tag stays distinct and also verifies matching GET/HEAD 304 responses.
The handler sets the tag and explicitly opts into revalidation; no cache
is created. The helper compares the UTF-8 header text exactly, without
Unicode normalization or arbitrary non-UTF-8 byte support.

The HTML-only `/catalog/specials` opts into freshness using just
`Last-Modified`, with no ETag. `If-None-Match: *` checks the existence of the
selected representation and takes precedence over `If-Modified-Since`
([RFC 9110 §13.1.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.2)).
Run the checker with `--wildcard-only` to verify its exact fresh HTML and
bodyless GET/HEAD 304 replies, retaining Last-Modified and Cache-Control
without generating an ETag.

The HTML preview also sets a fixed edition timestamp: the independent checker
verifies conditional GET and HEAD with equal, later and earlier dates, and a
non-matching ETag overriding an otherwise matching date.

From the checkout root, build and verify against an independent Python
HTTP client. The verifier starts the example on IPv4 loopback and stops it
after the requests.

```sh
moon build examples/catalog_view --target native --frozen --deny-warn
python3 -B examples/catalog_view/check.py _build/native/debug/build/examples/catalog_view/catalog_view.exe
```


## Localized suggestion form

POST a URL-encoded `title` field to `/catalog/suggestions/submit`. An empty
title returns 422: the validation schema version, `/title` path, `length`
code and length arguments stay the same, while only the human-readable
message changes between English and French. A normal nonempty title returns
a JSON receipt with the trimmed title; this demo does not store suggestions.
The scoped language layer sets `Content-Language` and `Vary: Accept-Language`.

After building the native example, run
`python3 -B examples/catalog_view/check.py PATH_TO_CATALOG_VIEW_EXE --suggestions-only`
to check the two error messages and a successful UTF-8 submission with an
independent client on the owned IPv4 loopback worker.


## Require a typed catalog selection

`GET /catalog/selection?limit=12&available=true` reads a required integer
and boolean with `Request::query_typed`. The handler separately bounds
`limit` to 1–20 and returns a JSON receipt with a number and a boolean,
not strings. After building, pass `--typed-query-only` to the checker to
verify the exact receipt with an independent owned HTTP client.

## Quote a reservation from typed form fields

POST URL-encoded `quantity=3&gift_wrap=1` to
`/catalog/reservations/quote`. The handler uses `Request::form_typed`
to read an integer and boolean before applying a quantity cap and calculating
a price in cents. The resulting JSON quote has quantity 3, gift-wrap true,
and total 5650 cents. It does not create a reservation. Use
`--typed-form-only` with the native checker to verify the exact HTTP body.

## Preview a streamed form

The bounded streaming route `POST /catalog/suggestions/preview` collects
one complete URL-encoded form with `req.validate_form_stream`. It validates
the title and preserves optional repeated `tag` fields in submission order
before returning a preview receipt, without saving a suggestion.
Use `--streamed-form-only` with the native checker to send three ordinary
HTTP/1.1 chunks that split UTF-8 percent escapes and verify the exact title
`Café & Tea` and ordered tags `書架`, `Café`.


### Verify streamed HTML

`GET /catalog/stream` renders the same layout as `GET /catalog` through
`Response::stream`, using `Template::render_chunks()` instead of first building
a whole-page output buffer. Verify the HTTP/1.1 chunked response, exact escaped
UTF-8, and byte-for-byte parity with the buffered route:

```sh
moon build examples/catalog_view --target native --frozen --deny-warn
python3 -B examples/catalog_view/check.py \
  _build/native/debug/build/examples/catalog_view/catalog_view.exe --streamed-html-only
```

The example has finite, small pieces; the check does not measure memory or
latency, and the API does not bound an individual piece.

## Verify checked bookmark links

The edition summary bookmark on `/catalog/browse` uses a named route and
a query with a valueless `copy` flag. `safe_url_href` checks the URL, then
`Piece::Value` escapes it for the quoted HTML attribute. The page source
contains `?edition=summer%20%26%20winter&amp;copy`; the parsed link keeps the
original `?edition=summer%20%26%20winter&copy`. The escaped ampersand stays
part of the edition value while the literal ampersand separates query fields.
After building the example, verify these links with Python's standard HTML
parser and HTTP client. The summary returns `Catalog edition: summer & winter`
and following the checked catch-all link returns the original UTF-8 shelf
section and tail segments.

The archive routes also exercise same-leading-prefix precedence. Registering
`/catalog/collections/{section}/archive/2027` before
`/catalog/collections/{section}/archive/{year:\\d+}` makes the featured-year
route reachable. `App::check` diagnoses the reversed order for an
earlier unguarded constraint. The archive fixture also constructs a
checked `DecimalParamGuard::for_pattern` for the constrained year capture
at startup. The guard is redundant with the digits constraint here but
verifies the checked API works with existing constrained patterns; a
word constraint can use it to narrow dispatch instead. The `overview`
literal does not satisfy the decimal constraint and stays reachable even
when registered afterward. The same checker sends ordinary GETs with
the decoded section `new books` and verifies each distinct handler at
`2027`, `2028`, and `overview`.

```sh
python3 -B examples/catalog_view/check.py \
  _build/native/debug/build/examples/catalog_view/catalog_view.exe --browse-only
```
