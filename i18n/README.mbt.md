# shanhai/i18n

Request-scoped language negotiation and a message catalog.

`Accept-Language` names the languages a client prefers; the framework has to
pick one it actually supports, remember it for the request, and label the
response so a shared cache does not hand one language's page to a reader of
another. This package owns that negotiation, the message lookup behind it, and
the response headers — without a process-level current locale.

```moonbit nocheck
///|
let catalog = @i18n.Catalog::new(default="en", locales=[
  ("en", [("hello", "Hello")]),
  ("zh", [("hello", "你好")]),
])

///|
let app = app.wrap(@i18n.layer(catalog))

///|
let app = app.get("/hello", req => {
  let locale = catalog.locale_of(req)
  @web.Response::text(catalog.message(locale, "hello").unwrap_or("Hello"))
})
```

## Public surface

- `LanguageTag` — a validated, normalized tag. `LanguageTag::parse` returns
  `None` on malformed input; `LanguageTag::text` returns the normalized text.
- `I18nError` — catalog construction failures: `InvalidLanguageTag(String)`,
  `MissingDefault(String)`, `DuplicateMessage(locale~, key~)`.
- `Catalog` — an immutable catalog. `Catalog::new(default~, locales~)`
  validates tags, appends repeated blocks for one locale, rejects duplicate
  keys, and requires the default to be among the locales.
  `Catalog::default_locale`, `Catalog::locales` (construction order, a copy),
  `Catalog::negotiate`, and `Catalog::message` read it.
- `Catalog::message_with_locale(locale, key)` returns `(text, source_locale)`
  with the same fallback as `message`. Use it when you need to know which
  catalog entry supplied a standalone message. It does not change the
  request locale or the layer's headers.
- `Catalog::locale_of(req)` — the request's locale: the explicit extension
  value when it parses, otherwise negotiation over every `Accept-Language`
  field.
- `set_locale(req, locale)` — record an explicit locale; an outer session or
  preference layer calls this before the negotiation layer, which never
  overwrites a valid explicit locale.
- `LOCALE_KEY` — the extension key (`"i18n.locale"`) for middleware that only
  has a `Request`.
- `layer(catalog)` — the middleware. It records the negotiated locale if the
  extension is absent or malformed, merges `Accept-Language` into `Vary`
  (preserving `*`), and adds `Content-Language` unless the handler set it or
  the status is bodyless. Error responses and router-synthesized 404/405/400
  go through the same path.

## Language tags

`LanguageTag` is a validated, normalized value type: trim plus ASCII lower-case,
then the RFC 4647 `language-range` shape (1–8 ASCII letters in the primary
subtag, 1–8 alphanumerics in later subtags, `-` separators, 256 bytes total).
The wildcard, empty subtags, non-ASCII text, and a trailing hyphen are rejected,
so a `LanguageTag` can always be written to `Content-Language` safely.

`LanguageTag::parse` returns `None` on malformed input rather than raising: a
bad tag usually comes from a client, and callers decide whether that is fatal.
For a tag that never reached a request (configuration, a CLI), `None` is a
startup error the application reports.

Applications that already have a desktop or deployment locale setting can
explicitly convert it with `LanguageTag::from_posix_locale("fr_CA.UTF-8")`,
which yields `fr-ca`. This covers a common subset of
[GNU libc's locale naming convention](https://sourceware.org/glibc/manual/latest/html_node/Locale-Names.html):
a two- or three-letter language, an optional two-letter territory after
`_`, and an optional encoding name after `.` (ASCII letters, digits, hyphens,
underscores, and dots). The encoding is ignored because it does not identify
a language. `C` and `POSIX` yield `None`, even with an encoding;
modifiers such as `@latin` also yield `None` rather than guessing the script.
The helper does not discover the process locale, look up system-specific
aliases, or change `LanguageTag::parse` and HTTP negotiation.

## Negotiation contract

- Ranges are ordered by RFC 9110 weight; equal weights keep field order.
  `q=0` refuses its tag and everything more specific, one-way: `en;q=0`
  refuses `en-GB`, but `en-GB;q=0` does not refuse `en`.
- A concrete range takes an exact catalog tag, then the longest catalog tag it
  extends (`en-GB` falls back to `en`), then the first catalog tag that extends
  it (`en` selects `en-GB`). When shortening a range, skip prefixes ending
  in an orphaned extension or private-use singleton such as `de-DE-u`
  ([RFC 4647 §3.4](https://datatracker.ietf.org/doc/html/rfc4647#section-3.4)).
- `*` picks among tags no positive concrete range claimed, preferring the
  default. `*;q=0` refuses nothing; it only means "no positive choice".
- The result is always one of `locales()`, so negotiation never answers 406.
- `Catalog::message` searches the locale and its shorter forms with the same
  singleton rule, then does the same for the default; a missing key returns
  `None`, never the key.

## Limits

- No CLDR plural rules, number/date formatting, or time zones. A plural is a
  key choice (`item_one` / `item_other`), not a lookup rule.
- No catalog files, JSON loader, or embedded resources. `Catalog::new` takes
  in-memory entries; loading them is the application's job.
- No process-level or thread-level current locale. Cooperative async interleaves
  requests on one thread, so language state lives in the request's extensions.
- Protocol-level rejections the server writes before entering the app (for
  example a malformed request line) carry no `Vary` or `Content-Language`.
  Neither do the framework's own 413/500 bodies: install the layer and set
  `Content-Language` in the handler if a body must be translated.

## Verify localization with response compression

From the checkout root, with Python 3 available:

```sh
moon run server/localized_interop --target native --frozen --deny-warn
```

The owned HTTP/1.1 loopback fixture composes the i18n and compression layers
on one route. An independent Python client verifies an English identity
response and a Chinese gzip response selected by weighted language ranges.
It checks both `Vary` dimensions on both representations, the corresponding
`Content-Language`, and exact UTF-8 bytes after independent decompression.
This verifies the origin's cache metadata, not a downstream cache.
