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
| `/users/{id:\\d+}` | one non-empty ASCII digit segment | `id` |
| `/users/{name:\\w+}` | ASCII letters, digits, or `_` | `name` |
| `/files/{path:*}` | everything after `/files/`, including `/files/` | `path` |

- A `{name}` segment matches exactly one non-empty segment; it never crosses a `/`.
- `{name:*}` is a catch-all and must be the last segment.
- Parameter names use ASCII letters, digits, and underscores.
- Trailing slashes are significant; `/users` and `/users/` are different routes.

## Precedence

1. Static-only patterns are tried first, in registration order.
2. Patterns with dynamic segments follow, ordered by the number of their leading
   static segments (more first); among ties, registration order decides.
3. A catch-all registered before a same-prefix dynamic route makes that route
   unreachable, which `App::check` rejects at startup; registered after one, it
   serves only the paths the earlier route does not match.

Precedence is deterministic and documented, so route behavior is preserved
across refactors.

## Method mismatch

A path that matches at least one route but no route for the request's method is
answered `405 Method Not Allowed` with an `Allow` header listing the verbs that
do match. A path that matches nothing is `404`.

## Common failures

- **404 from a catch-all shadowing a static route** — static routes always win,
  so check the static pattern for a typo or a trailing slash.
- **A path parameter cannot contain `/`** — use `{name:*}` for the remainder.
- **A malformed percent escape or a dot segment is a 400, not a 404** — the
  request path is canonicalized once (`web.canonicalize_path`) before matching;
  `App::resolve` returns `Resolved::BadRequest` for an undecodable target.
  `Pattern::match_path` itself takes an already-canonical path and an optional
  `decode~` hook, and returns `None` for a plain shape mismatch.
- **Path captures are decoded exactly once** — `/users/%252e%252e` captures
  `"%2e%2e"`, not `".."`. Do not decode a capture again before using it.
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
