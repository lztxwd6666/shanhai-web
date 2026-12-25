# shanhai/http

Wire types and pure codecs for HTTP/1.x: methods, statuses, headers, request
and response heads, body framing, and URI percent coding.

The parser consumes bytes; this package does not open sockets. For a standalone
application using it together with the router, see the
[verified targets and consumer command](../docs/COMPATIBILITY.md#platform-support).

Parse a complete request head from bytes, then read its path and query
separately. `Incomplete` means the head needs more bytes.

```mbt check
///|
test "read the path and query from an HTTP request head" {
  let raw = b"GET /greet?name=ada HTTP/1.1\r\nHost: localhost\r\n\r\n"
  match @http.parse_head(raw, limits=@http.default_limits) {
    @http.Parsed::Complete(req, consumed) => {
      assert_eq(consumed, raw.length())
      assert_eq(req.path(), "/greet")
      let query = @http.Query::parse(req.query_string().unwrap_or(""))
      assert_eq(query.get("name"), Some("ada"))
    }
    @http.Parsed::Incomplete => fail("expected a complete request head")
  }
}
```

### Response heads

Use `parse_response_head` for the start of an HTTP/1.x response.
`ParsedResponseHead::Complete(head, consumed)` returns a `ResponseHead`
with the version, numeric status and fields. The reason phrase is ignored.
`consumed` ends at the empty line, even when the buffer also contains body
bytes. The parser does not read a response body or decide whether one is
allowed; a HEAD response can have a Content-Length field without a body.
`Incomplete` means more bytes are needed within the head budget.

## Limits

Every parser accepts an explicit `Limits` value. The defaults follow common
production HTTP servers and are defined once in `parse.mbt`:

| knob | default | meaning |
|---|---|---|
| `head` | 16 KiB | request or status line, all header lines, and terminating empty line |
| `fields` | 100 | header field count |
| `line` | 8 KiB | a single header line |

## Host

The HTTP/1.x parser checks the received `Host` lines before constructing
the request. HTTP/1.1 requires exactly one usable host, including for
absolute-form targets. HTTP/1.0 may omit it. For an absolute HTTP(S) URI,
the target authority, not the received field, decides the routed host.
The programmatic `Request::new` constructor is not a wire validator.

## Cookies

`Cookie` parses both directions: a `Cookie` request header into name/value
pairs, and one `Set-Cookie` value into a struct with its attributes. Formatting
goes back out with `to_set_cookie`.

## Forms and multipart

`Form::parse` decodes `application/x-www-form-urlencoded` (a query string in a
body, so it reuses the query decoder). `parse` decodes a buffered
`multipart/form-data` body with mandatory limits: number of parts, bytes per
part, and total bytes. Quoted Content-Disposition field names and display
filenames preserve embedded semicolons, such as `notes; December.txt`, and
decode escaped quotes and literal backslashes in quoted parameters. For
example, `filename="Field \"Notes\".txt"` provides the display filename
`Field "Notes".txt`. Unquoted values and percent text are left unchanged.
The filename remains client-supplied metadata, not a storage key. MIME
preamble text is ignored: the opening delimiter must start the body or
follow CRLF, even if the preamble names the delimiter in a sentence
([RFC 2046 §5.1.1](https://www.rfc-editor.org/rfc/rfc2046.html#section-5.1.1)).
Part payloads are separated at CRLF-prefixed delimiters, not bare boundary-shaped
substrings in the middle of a file. The framing CRLF is removed, while the
file's own trailing CRLF is preserved, matching the streaming reader.

## Framing

`framing_of` rejects a message carrying both `Content-Length` and
`Transfer-Encoding`; that ambiguity is the request-smuggling class, not a
compatibility problem to paper over.

For a complete or buffered prefix, `decode_chunked` returns the decoded bytes
and the number of wire bytes consumed. To stream data within a single chunk,
`parse_chunk_prefix` reports its size and the bytes in the size line without
waiting for the data. A zero size is reported only once the trailers and
final empty line have arrived; the consumed count then includes them.

`Response::write_stream_head` is the stream counterpart of `write_head_with`.
Pass `length=Some(n)` for an exact length, including a known zero, or
`length=None` when unknown. An unknown length is omitted on HEAD. For GET
the body must be chunked on HTTP/1.1 or ended by a close on HTTP/1.0.

## HTTP dates

The [IMF-fixdate reference test](date_imf_reference_test.mbt) checks both
formatting and parsing against Python's UTC `datetime` and
`email.utils.format_datetime(usegmt=True)`. Its 20 fixed instants are the
last second of February and December and the first second immediately
after each, in 1900, 1969, 1970, 2000, and 2100. These cover negative
Unix timestamps, the epoch rollover, and the Gregorian century rule.
Run `moon test http/date_imf_reference_test.mbt --target native --frozen --deny-warn`.

`parse_http_date` resolves obsolete RFC 850 two-digit years
relative to the current UTC time, as required by RFC 9110. For replay or
tests, use `parse_http_date_at(text, received_at=...)` with the receive time
in UTC epoch seconds. IMF-fixdate and asctime carry the full year and do not
depend on the receive time.
