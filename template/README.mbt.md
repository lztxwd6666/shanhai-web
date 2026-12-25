# shanhai/template

HTML rendering that escapes by default, for every context a server-side page
puts data in.

```moonbit nocheck
///|
fn greeting(user_name : String) -> Template {
  Template::new([
    Piece::Text("<h1>"),
    Piece::Value(user_name),
    Piece::Text("</h1>"),
  ])
}
```

`Template::new` copies the piece list, so reusing the input array for another
page does not change an earlier template.

Use `Template::concat([heading, details, footer])` to assemble reusable
templates in order and render them together. The result owns its piece list.
Each piece keeps its explicitly chosen context: composition does not infer
what context neighboring markup puts a piece in.

Use `Template::join(rows, separator=divider)` when reusable fragments need a
separator between them. The divider is itself a template: its interpolations
use their own escaping contexts, and it is never emitted before the first or
after the last fragment. This does not add a template language or named blocks.

`Value` is escaped; `Trusted` is rendered as-is and must be named explicitly, so
the unsafe path is visible in the source.

For a real request-driven example, see the [catalog search page](../examples/catalog_view/README.md).
It uses ordinary MoonBit filtering and an explicit empty-state branch,
composing reusable escaped cards and a search form into the same layout
each request. The independent HTTP client confirms the redisplayed form
value and result list.

## Rendering to bytes

Use `render()` for a String and `render_utf8()` for a UTF-8 response body
or a byte cache. Both use the same escaping rules.

```moonbit nocheck
///|
async fn welcome_page(cache : @cache.Lru) -> @web.Response {
  let bytes = @cache.get_or_load(cache, "page:welcome", ttl_s=30L, () => {
    @template.Template::new([
      @template.Piece::Text("<h1>"),
      @template.Piece::Value("Café & tea"),
      @template.Piece::Text("</h1>"),
    ]).render_utf8()
  })
  @web.Response::bytes(bytes).header("Content-Type", "text/html; charset=utf-8")
}
```

Use a key that identifies the rendered variant. If the page varies by locale,
include the locale in the key; do not share personalized HTML under a public key.

### Stream a rendered page

Use `render_chunks()` when a handler wants UTF-8 output without allocating one
buffer for the entire rendered page. It lazily yields one byte chunk for each
nonempty rendered piece, in order, using the same escaping as `render_utf8()`:

```moonbit nocheck
///|
fn stream_page(page : Template) -> @web.Response {
  @web.Response::stream(async fn(sink) {
    let chunks = page.render_chunks()
    while chunks.next() is Some(chunk) {
      @web.BodySink::write(sink, chunk)
    }
  }).header("Content-Type", "text/html; charset=utf-8")
}
```

Each iterator snapshots the piece descriptors, so later changes to the source
template's array do not change an in-progress rendering. It does not copy or
encode the whole rendered page up front. Each escaped piece is buffered as a
whole, so a large piece can yield a large chunk; this is not an independent
memory cap. For well-formed Unicode, joining the chunks yields the same bytes
as `render_utf8()`. Ill-formed UTF-16 is normalized lossily per chunk here,
rather than after concatenation. Keep using `render_utf8()` if you need the
complete bytes before responding. The [catalog loopback check](../examples/catalog_view/README.md#verify-streamed-html)
compares the streamed layout byte-for-byte with the buffered page.

## Contexts

`Piece::Value` is correct for HTML text and quoted attribute values
(`<p>…</p>`, `class="…"`). Any other position needs its own rule, which
`Piece::ValueIn(Context, value)` selects:

| context | use for | neutralizes |
|---|---|---|
| `Context::Html` | text, quoted attributes | `& < > " '` |
| `Context::UnquotedAttribute` | `href=/u/…` | the HTML set plus space, tab, LF, CR, FF, `=` and backtick |
| `Context::Url` | a query key or value, one URL component | everything outside `A-Z a-z 0-9 - . _ ~` (`& = ? # / :` included) |
| `Context::JavaScript` | a string literal in `<script>` | `& < > " ' /`, backslash, CR/LF, controls, U+2028/U+2029 |
| `Context::Css` | a string or `url(…)` in `<style>` / `style="…"` | backslash, quotes, `( ) : ; ,`, `< > &`, newlines, controls |

```moonbit nocheck
///|
fn link(query : String, label : String) -> Template {
  Template::new([
    Piece::Text("<a href=\"/search?q="),
    Piece::ValueIn(Context::Url, query),
    Piece::Text("\" onclick=\"go('"),
    Piece::ValueIn(Context::JavaScript, label),
    Piece::Text("')\">"),
    Piece::Value(label),
    Piece::Text("</a>"),
  ])
}
```

Each rule is also available as a function for a caller that assembles a string
by hand: `escape_html`, `escape_unquoted_attribute`, `escape_url`,
`escape_js_string`, `escape_css`, and `escape(Context, value)`.

## Untrusted URLs

Use `Context::Url` for one query value or path component. For a whole URL,
`safe_url_href` checks the leading scheme and retains URL delimiters such as
`?` and `&`. It removes embedded tabs and newlines and trims surrounding
spaces. Existing well-formed percent triplets in the URL are preserved,
including their hex-digit spelling, so serializing a named route or a query
with already-encoded values does not change those values. A raw percent
without two hexadecimal digits is encoded as `%25`. For an unencoded value
that may contain literal percent triplets, encode it as a single URL component
with `escape_url` first. Allowed schemes are `http`, `https`, `mailto`,
`tel`, `ftp`, and `sms`; a raw ampersand or control in the scheme region is
rejected.
Handle `InvalidUrl::Empty` or `InvalidUrl::InvalidScheme` if the page needs
a fallback. Checking the scheme does not restrict the destination host.

**The returned string is URL text, not HTML.** Use `Piece::Value` inside a
quoted `href` or `src`, not `Trusted`. Otherwise a URL ending in a query
flag such as `&copy` can turn into a different link when HTML is parsed.

```mbt check
///|
test "render a checked URL in a quoted link attribute" {
  let href = safe_url_href(
    "/catalog/summary?edition=summer%20%26%20winter&copy",
  )
  let page = Template::new([
    Piece::Text("<a href=\""),
    Piece::Value(href),
    Piece::Text("\">Edition summary</a>"),
  ])
  assert_eq(href, "/catalog/summary?edition=summer%20%26%20winter&copy")
  assert_eq(
    page.render(),
    "<a href=\"/catalog/summary?edition=summer%20%26%20winter&amp;copy\">Edition summary</a>",
  )
}
```

The [catalog browse check](../examples/catalog_view/README.md#verify-checked-bookmark-links)
parses the rendered attributes and follows the complete serialized bookmark
and named catch-all path, verifying the decoded edition and path segments.

## Reuse a layout with named slots

`TemplateLayout::new` takes an ordered array of `LayoutPart` values:
`Fragment` for fixed content and `Slot` for a named position with a default
fragment. Call `compose(slots=...)` to replace only the slots needed for
a page. `LayoutError` reports empty or duplicate declarations and unknown
replacement names. The result is a regular `Template`; composing never
pre-renders fragments or changes their escaping contexts. Choose the
appropriate escaping context for each insertion position.

## Join only visible items

An empty template still occupies a position in `Template::join`. If an
optional item is hidden, omit its fragment before joining so it does not
leave a separator. Choose an explicit fallback when no items are visible.

```mbt check
///|
test "optional notices do not leave separators" {
  let render = fn(notices : Array[String?]) {
    let visible = notices.filter_map(fn(notice) {
      notice.map(label => Template::new([Piece::Value(label)]))
    })
    if visible.is_empty() {
      Template::new([Piece::Text("No notices")]).render()
    } else {
      Template::join(visible, separator=Template::new([Piece::Text(" | ")])).render()
    }
  }
  assert_eq(
    render([Some("Maps & trails"), None, Some("Hours")]),
    "Maps &amp; trails | Hours",
  )
  assert_eq(render([None, Some("Hours")]), "Hours")
  assert_eq(render([None]), "No notices")
}
```

## Limits

Auto-escaping is context-blind: it applies the rule you name and nothing else.
`safe_url_href` blocks script schemes but does not pin the origin; a page that
accepts a user-chosen absolute URL still has to allowlist its host. `Trusted`
performs no escaping at all; only pass it markup that is already safe for its
position.

This is not a template language. MoonBit has no macros, so a template language
would be interpreted at run time; that is a separate project. `Template` covers
the common case: a page assembled from literal markup and values.

## Runnable catalog example

The comparison form demonstrates POST–redirect–GET: the user can refresh or
bookmark the escaped result without submitting the form again.

Run `SHANHAI_HOST=127.0.0.1 moon run examples/catalog_view --target native`
and open `http://127.0.0.1:8080/catalog` and `/catalog/specials`.
Both pages reuse one layout, one escaped card, and the same footer. The first
joins two cards with a divider; the second overrides the title and shows
only the featured card. This is programmatic composition, not a file-based
template language, automatic inheritance, or hot reload.
