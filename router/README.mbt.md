# shanhai/router

Path pattern compilation and matching.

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
| `/files/{path:*}` | `/files/` and everything under it | `path` |

`rank_by_static_prefix` is the precedence rule: static routes win over dynamic
ones, and among dynamic routes the one with the longer static prefix wins.
Registration order breaks remaining ties. `web.App` applies it to its dynamic
buckets; there is no second route table in this package.
