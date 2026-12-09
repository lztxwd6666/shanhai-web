---
name: shanhai-router
description: Shanhai route pattern syntax, matching precedence, and route-table behavior. Use when the user asks about path parameters, wildcard routes, route conflicts, 404/405 behavior, trailing slashes, or why a Shanhai route did not match.
---

# Shanhai Router

## Syntax

| pattern | matches | captures |
|---|---|---|
| `/` | only `/` | — |
| `/users` | `/users` | — |
| `/users/` | `/users/` only | — |
| `/users/{id}` | one non-empty path segment | `id` |
| `/files/{path:*}` | everything after `/files/`, including `/files/` | `path` |

- A `{name}` segment matches exactly one non-empty segment; it never crosses a `/`.
- `{name:*}` is a catch-all and must be the last segment.
- Parameter names use ASCII letters, digits, and underscores.
- Trailing slashes are significant; `/users` and `/users/` are different routes.

## Precedence

1. Static-only patterns are tried first, in registration order.
2. Patterns with dynamic segments follow, ordered by the length of their leading
   static prefix (longer first), then registration order.
3. Catch-alls therefore lose to every other route on the same prefix.

This matches actix-web's `ResourceDef` ordering closely enough that routes ported
from actix keep their meaning.

## Method mismatch

A path that matches at least one route but no route for the request's method is
answered `405 Method Not Allowed` with an `Allow` header listing the verbs that
do match. A path that matches nothing is `404`.

## Common failures

- **404 from a catch-all shadowing a static route** — static routes always win,
  so check the static pattern for a typo or a trailing slash.
- **A path parameter cannot contain `/`** — use `{name:*}` for the remainder.
- **Percent-decoding failures make the match fail silently** — `Pattern::match_path`
  returns `None` rather than raising; look at the raw target if needed.
- **A query string is not part of routing** — only the path is matched.

## API

```moonbit
let p = @router.Pattern::compile("/users/{id}") catch { _ => ... }
let params = p.match_path("/users/42")     // Some([("id", "42")])

// Precedence (static first, then longest static prefix): `web.App` applies
// this to its dynamic buckets, and the comparator is exported for a custom
// table of your own.
let ranked = @router.rank_by_static_prefix(routes, prefix_of=r => r.pattern.static_prefix_len())
```
