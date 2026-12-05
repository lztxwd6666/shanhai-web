# shanhai/client

An HTTP client with connection reuse, redirects, and cookies.

```moonbit nocheck
let client = Client::new()
defer client.close()
let response = client.send(
  Request::new(verb="GET", url="https://example.com/")
)
println(response.status)
println(response.text())
```

## What it adds over the transport

The standard library's `ClientConnection` sends one request and exposes the
socket. A service needs three things on top of that:

| Concern | Behaviour |
|---|---|
| Pooling | an idle keep-alive connection is keyed by origin and reused; at most `max_idle_per_host` are kept |
| Redirects | `301`/`302`/`303`/`307`/`308` followed up to `max_redirects` times, with the method rewritten per RFC 9110 §15.4 |
| Cookies | `Set-Cookie` stored per host and sent back on later requests |

A connection that fails before a response is read is retried **once** on a fresh
connection, which is what handles a server that closed an idle pooled connection.

## Deliberately not here

- **HTTP/2.** The transport negotiates HTTP/1.1. The server side speaks HTTP/2
  (see `shanhai/http2`); the client side would need ALPN in a client binding.
- **Proxies.** The transport supports them; this package does not surface them.
- **Automatic retries.** A retry beyond the stale-connection case needs
  idempotency knowledge the client does not have.

## URLs

`Url::parse` handles `http` and `https`, an optional port, an optional query, and
IPv6 literals. A fragment is not part of the path a server sees and is left as
written; a caller that needs it strips it first.
