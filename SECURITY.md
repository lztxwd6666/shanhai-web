# Security policy

## Reporting a vulnerability

Do not open a public issue for a security problem. Report it privately (GitHub
security advisory, or email the maintainers if an advisory is unavailable) with:

- the affected package and version,
- a minimal reproduction (a byte sequence, a config, or a short program),
- the impact you believe it has.

You will get an acknowledgement, and a fix plus a `CHANGELOG` entry with the
version that carries it. Credit is given unless you ask otherwise.

## Scope

In scope: the HTTP/1.1 parser and encoder, the server driver, the TLS binding,
static-file resolution, the WebSocket frame codec and handshake, and session
cookie signing.

Out of scope: the example applications; anything that requires modifying the
deployment or the host.

## Designing around this framework

Things a user of Shanhai must still get right themselves, and which a review
should check:

- **TLS certificates** are provided by you and loaded at startup; the framework
  refuses a key that does not match the leaf, but it will not renew anything.
- **Session secrets** must be at least 16 random bytes; the framework will not
  generate one for you and will not warn about a weak one.
- **Rate limiting** and **authentication** are application concerns; Shanhai
  provides the middleware primitive but no policy.
- **Request bodies** are capped; the cap is per server config, so raise it
  deliberately.
