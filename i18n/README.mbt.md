# shanhai/i18n

Request-scoped language negotiation and a message catalog.

`Accept-Language` names the languages a client prefers; the framework has to
pick one it actually supports, remember it for the request, and label the
response so a shared cache does not hand one language's page to a reader of
another. This package owns that negotiation, the message lookup behind it, and
the response headers — without a process-level current locale.

```moonbit nocheck
///|
let tag = @i18n.LanguageTag::parse(" ZH-Hant-TW ")
// Some(tag); tag.text() == "zh-hant-tw"
```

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

## Limits

- No CLDR plural rules, number/date formatting, or time zones. A plural is a
  key choice (`item_one` / `item_other`), not a lookup rule.
- No catalog files, JSON loader, or embedded resources. `Catalog::new` takes
  in-memory entries; loading them is the application's job.
- No process-level or thread-level current locale. Cooperative async interleaves
  requests on one thread, so language state lives in the request's extensions.
