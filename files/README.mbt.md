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

- Ranges on GET (`206`, `416`), ETags, `Last-Modified`, and `304` conditionals.
  HEAD ignores `Range` and reports metadata for the whole file. With
  `FilesConfig.ranges` set to `false`, full responses advertise
  `Accept-Ranges: none`, whether buffered or streamed
  ([RFC 9110 §14.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-14.3)).
- `If-Match` / `If-Unmodified-Since` evaluation in `conditional.mbt`.
- Directory index files and optional listings.
- MIME lookup by extension.
- Traversal protection: `..` after percent-decoding, backslashes, and NUL bytes
  are rejected; containment is checked on resolved components, not string
  prefixes.

## Streaming

A body longer than `FilesConfig.stream_threshold` is not read into memory. The
handler returns a stream whose producer opens the file, reads it in 64 KiB
chunks, and writes each chunk as it arrives, so the memory one request holds
does not grow with the size of the file. The threshold defaults to one mebibyte.

```moonbit nocheck
///|
let config = { ..FilesConfig::new("/srv/www"), stream_threshold: 0L, }
```

`stream_threshold` is the largest size that is still buffered: a body of
exactly the threshold is buffered, and one byte more streams. Zero streams
every non-empty body.

The length of a streamed body travels in the response, not in a header, and the
driver turns it into `Content-Length`. A `HEAD` of a large file therefore
reports the size of the file without reading it, and the body is never
buffered.

A GET with `Range` is streamed the same way when the range is over the
threshold, so a download can resume (`206` with `Content-Range`) without the
whole range being held in memory. A request for several ranges whose parts
together are over the threshold falls back to the full representation: a
multipart body cannot be streamed without knowing its boundary before the
first byte, and a server may ignore a `Range` (RFC 9110 §14.2).

Two things follow from streaming:

- **A streamed response is not compressed.** `middleware.compress` skips
  streaming responses, so a text file over the threshold is sent uncompressed.
  Raise the threshold to keep compressible files in memory, or put a CDN or a
  build step that produces pre-compressed siblings in front of the server.
- **The memory below the threshold is still per request.** A body just under
  the threshold costs that much memory per concurrent request, plus the copy
  the compressor makes. The threshold bounds one request, not the server.
