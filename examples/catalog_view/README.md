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

The sample also opts into `App::with_trailing_slash_redirect()`. For example,
`GET /catalog/summary/?edition=summer%20guide` returns 308 with the relative
`Location: /catalog/summary?edition=summer%20guide`. Following it returns
`Catalog edition: summer guide`. The same redirect to a HEAD request sends
no response body. The option only redirects eligible static route misses.

The link on `/catalog/browse` uses the named catch-all route for shelf items.
Pass decoded path segments to `url_for_with_tail`, not an already-escaped
path. The independent client follows the HTML link and checks the decoded
section `new books` and item tail `été/Volume 1` at the destination.

From the checkout root, build and verify against an independent Python
HTTP client. The verifier starts the example on IPv4 loopback and stops it
after the requests.

```sh
moon build examples/catalog_view --target native --frozen --deny-warn
python3 -B examples/catalog_view/check.py _build/native/debug/build/examples/catalog_view/catalog_view.exe
```
