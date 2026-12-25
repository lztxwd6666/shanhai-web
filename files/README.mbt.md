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
  Byte range units are compared case-insensitively ([RFC 9110 §14.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-14.1));
  `bytes=0-3` and `Bytes=0-3` select the same bytes.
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

## Cache validators

A GET or HEAD with `If-None-Match: *` returns a bodyless 304 for an
existing regular file, even with `FilesConfig.etags` disabled. The wildcard
checks for the representation, not for a tag ([RFC 9110 §13.1.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.2)).
A named tag cannot match an untagged file, and a missing file stays 404.

Disk ETags include the size and full modification timestamp when available.
This changes existing tags once on upgrade. `Last-Modified` still has
whole-second HTTP-date precision. Tags are based on metadata, not the file
contents: filesystems with coarse timestamps, edits that preserve timestamps,
or a size-only fallback when the timestamp is unavailable can still produce
the same tag for different bytes.

## Streaming

A full file longer than `FilesConfig.stream_threshold` is not buffered. The
handler returns a stream whose producer opens the file, reads it in 64 KiB
chunks, and writes each chunk as it arrives, so the memory one request holds
does not grow with the size of the file. The threshold defaults to one mebibyte.

```moonbit nocheck
///|
let config = { ..FilesConfig::new("/srv/www"), stream_threshold: 0L, }
```

For a full file or a single byte range, the threshold compares the file
bytes being sent. Exactly the threshold is buffered; one byte more streams.
Zero streams every non-empty full file or single-range body.

The length of a streamed body travels in the response, not in a header, and the
driver turns it into `Content-Length`. A `HEAD` of a large file therefore
reports the size of the file without reading it, and the body is never
buffered.

A GET with a single range over the threshold streams a `206` with
`Content-Range`, so a download can resume without buffering the whole range.

For several ranges, the handler compares the sum of their **file bytes**
with the threshold. If that sum fits, it buffers a `206 multipart/byteranges`
body. Boundaries and per-part headers add to the size, so the buffered body
can be larger than the threshold. If the sum exceeds the threshold, the
handler sends a full `200` instead, streaming it when the full file exceeds
the threshold.

To verify CSV delivery over a real connection, run the native loopback
fixture with Python 3:

```sh
moon build server/files_interop --target native --release --frozen --deny-warn -j 1
_build/native/release/build/server/files_interop/files_interop.exe
```

It creates a disposable UTF-8 CSV and uses one HTTP/1.1 connection. HEAD
checks the media type, size, and validator. A matching If-Range selects
two byte ranges whose nine file bytes fit the buffering threshold. Python's
MIME parser checks both parts' types, byte offsets and exact payloads,
including a UTF-8 field. A second mount disables ETags: wildcard GET/HEAD
return 304, an explicit tag gets the file, and an absent file stays 404.
The final GET streams the complete CSV on the same connection.

### Verify byte range unit spelling over HTTP/2

Using the same native fixture and a curl build with HTTP/2 support, run the
focused loopback check:

```sh
SHANHAI_FILES_H2_RANGE_UNIT=1 _build/native/release/build/server/files_interop/files_interop.exe
```

An independent HTTP/2 client first obtains the CSV's HEAD metadata and ETag.
It then sends two ordinary matching If-Range GETs, one using `bytes=0-3` and
one `Bytes=0-3`. Both must return 206, the same Content-Range and validator,
and the exact four bytes `item`. The check refuses an HTTP/1 fallback.

This example requests two one-byte ranges. At a two-byte threshold the
multipart body is buffered; at a one-byte threshold the same request gets
a full streamed response.

```mbt check
///|
async test "multipart threshold counts file bytes before framing" {
  let dir = @fs.tmpdir(prefix="shanhai-multipart-guide-")
  defer @fs.remove(dir, recursive=true)
  @fs.write_text(dir + "/data.txt", "0123456789")
  let headers = @http.Headers::new()
  headers.add("Range", "bytes=0-0,4-4")
  let request = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/data.txt",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  let base = @files.FilesConfig::new(dir)
  let at_limit = @files.files({ ..base, stream_threshold: 2L, })
  let partial = at_limit(request)
  assert_eq(partial.inner().status().code, 206)
  assert_false(partial.is_streaming())
  assert_true(partial.inner().body().bytes_of().length() > 2)
  let below = @files.files({ ..base, stream_threshold: 1L, })
  let full = below(request)
  assert_eq(full.inner().status().code, 200)
  assert_true(full.is_streaming())
  assert_eq(full.stream_length(), Some(10L))
}
```

Two things follow from streaming:

- **A streamed response is not compressed.** `middleware.compress` skips
  streaming responses, so a streamed file response is sent uncompressed.
  Raise the threshold to keep compressible files in memory, or put a CDN or a
  build step that produces pre-compressed siblings in front of the server.
- **The threshold is not a memory limit.** Allow for multipart framing,
  any compression buffers, and several buffered responses at once.
