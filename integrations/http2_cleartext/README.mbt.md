# shanhai/integrations/http2_cleartext

Use `get_once_numeric` to open one explicitly selected numeric TCP peer,
send a bodyless GET using cleartext HTTP/2 prior knowledge, and close the
transport. The supplied origin controls the HTTP authority and path, not
the TCP peer. Use only for a service known to accept plaintext prior knowledge.

Use `head_once_numeric` for the same one-shot connection with HEAD. The
response body is empty; a representation `Content-Length` remains available.

Use `get_once_numeric_with_credit` for a larger buffered GET. It advertises
a fixed 1 MiB receive window before the request, accepts a caller-selected
body limit of at most 1 MiB, and does not replenish credit during the response.
The default GET and HEAD limits remain unchanged.

This native integration does not perform DNS, TLS/ALPN, protocol upgrade,
fallback, retry, multiplexing or connection reuse. It does not alter
`Client::send`. The callback exchange's frame and body bounds still apply.

Use `get_once_numeric_detailed` to return trailers separately from the response
head. It accepts a typed `receive_window` option: the default window is unchanged,
and `@client.LargerWindow` permits a caller-selected body cap up to 1 MiB.
The connector still uses one explicit numeric peer and closes it afterward.
