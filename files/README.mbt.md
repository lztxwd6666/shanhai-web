# shanhai/files

Static file serving.

```moonbit nocheck
///|
let app = app.get(
  "/static/{path:*}",
  files(FilesConfig::new("/srv/www"), prefix="/static"),
) catch {
  ...
}
```

- Ranges (`206`, `416`), ETags, `Last-Modified`, and `304` conditionals.
- `If-Match` / `If-Unmodified-Since` evaluation in `conditional.mbt`.
- Directory index files and optional listings.
- MIME lookup by extension.
- Traversal protection: `..` after percent-decoding, backslashes, and NUL bytes
  are rejected; containment is checked on resolved components, not string
  prefixes.
