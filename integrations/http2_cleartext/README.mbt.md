# shanhai/integrations/http2_cleartext

Use `get_once_numeric` to open one explicitly selected numeric TCP peer,
send a bodyless GET using cleartext HTTP/2 prior knowledge, and close the
transport. The supplied origin controls the HTTP authority and path, not
the TCP peer. Use only for a service known to accept plaintext prior knowledge.

This native integration does not perform DNS, TLS/ALPN, protocol upgrade,
fallback, retry, multiplexing or connection reuse. It does not alter
`Client::send`. The callback exchange's frame and body bounds still apply.
