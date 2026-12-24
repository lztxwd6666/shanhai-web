# shanhai/router

Path pattern compilation and matching.

A route also works without an HTTP server: pass the path from a parsed request
head to `match_path`. The [standalone consumer](../scripts/check_local_consumer.py)
runs this flow on both `wasm` and `wasm-gc`.

```moonbit nocheck
let p = Pattern::compile("/users/{id}/posts/{rest:*}")

match p.match_path("/users/42/posts/a/b") {
  Some(params) => println(params)   // [("id", "42"), ("rest", "a/b")]
  None => println("no match")
}
```

## Syntax

| pattern | matches | captures |
|---|---|---|
| `/users` | `/users` only | — |
| `/users/` | `/users/` only (trailing slash is significant) | — |
| `/users/{id}` | `/users/<one segment>` | `id` |
| `/users/{id:\\d+}` | one non-empty segment of ASCII digits | `id` |
| `/users/{name:\\w+}` | one non-empty segment of ASCII letters, digits, or `_` | `name` |
| `/files/{path:*}` | `/files/` and everything under it | `path` |

Constraints are the two closed ASCII classes `\\d+` and `\\w+`; they match the
canonical segment without decoding percent escapes, so arbitrary regexes and
other specs are rejected at compile time. A constrained capture ranks and
captures like an ordinary dynamic segment.

Pass a canonical path to `matches` or `match_path`. Use `matches` for a
boolean check without collecting parameters. The optional `decode~` callback
on `match_path` runs only after all literals and required segments match,
once per capture in order. Returning `None` rejects the match and skips
the remaining captures.

## Ranking candidates

`rank_by_static_prefix` returns a sorted copy of the supplied candidates,
with higher `prefix_of` scores first. Ties keep their input order. The helper
does not match paths or put static patterns into a separate group.

In this mixed list, both dynamic patterns have two leading static segments.
They sort ahead of the one-segment static pattern, without changing their
relative order.

```mbt check
///|
test "rank a mixed list by leading static segments" {
  let patterns = [
    @router.Pattern::compile("/about"),
    @router.Pattern::compile("/catalog/items/{id}"),
    @router.Pattern::compile("/catalog/brands/{id}"),
  ]
  let ranked = @router.rank_by_static_prefix(patterns, prefix_of=pattern => {
    pattern.static_prefix_len()
  })
  assert_eq(ranked.map(pattern => pattern.source()), [
    "/catalog/items/{id}", "/catalog/brands/{id}", "/about",
  ])
  assert_eq(patterns[0].source(), "/about")
}
```

When routing a request, `web.App` checks matching static routes before
dynamic candidates. It uses the helper to order the dynamic candidates;
the sorted list in this example is not a request's dispatch order.
