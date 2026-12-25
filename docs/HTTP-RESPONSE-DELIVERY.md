# HTTP/1.1 client response delivery

Status: implemented in the forward-proxy exchange; this note records the
response-framing rules it follows.

The [forward writer](../client/forward_proxy_writer.mbt) and
[response-head decoder](../http/parse_response.mbt) are pure codecs. The
[in-memory composition fixture](../client/forward_exchange_contract_test.mbt)
checks that a plain forward GET carries the destination Host and that response
head lengths leave the final body bytes available. The actual exchange lives in
[`forward_exchange_once.mbt`](../client/forward_exchange_once.mbt) and
[`forward_exchange_stream.mbt`](../client/forward_exchange_stream.mbt); see the
[HTTP client reference](../client/README.mbt.md) for supported proxy modes and
their limits.

The exchange must keep the request method and response status when deciding
how many bytes remain. The header-only framing helper cannot decide these cases
on its own:

| Ordinary response | What the exchange must do |
|---|---|
| GET 200 with `Content-Length: 5` | Read exactly five content bytes. EOF before five is an incomplete response, not a short success. |
| HEAD 200 with `Content-Length: 42` | Return the header as representation metadata without waiting for 42 bytes or charging them to the body limit. |
| 103 Early Hints followed by 200 | Advance past the informational head without reading its body. Keep the unread suffix for the final response. An informational head alone is not a completed exchange. |
| 204 No Content or 304 Not Modified | End at the empty line after the fields. A 304 can carry the length of the corresponding 200 as metadata. |
| 205 Reset Content | Do not expect content, but complete the applicable message framing. `Content-Length: 0` is an ordinary way to mark that boundary. |

The framing order is defined in [RFC 9112 §6.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3).
HEAD and 304 length metadata are covered in [RFC 9110 §8.6](https://www.rfc-editor.org/rfc/rfc9110.html#section-8.6),
and [RFC 9110 §15.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.2)
addresses informational replies before a final response. The 205 restriction
in [RFC 9110 §15.3.6](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.3.6)
is about content, not an additional exception to the HTTP/1.1 framing order.

Shanhai's `Status::allows_body` is used when **writing** server content. Do
not use it as the only condition for finishing an outbound client read. Before
reusing a connection, verify that the exchange consumed each supported message
exactly. A response form that is not implemented should report unsupported
framing instead of returning a partial success. The one-shot exchange does not
add automatic retries or proxy fallback.
