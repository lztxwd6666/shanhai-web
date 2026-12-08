# Routing Canonicalization (P0-2) — Design and Test Plan

Status: **implemented**. The canonical-path matching, per-segment decoding, the
400 on an invalid escape, and the compile-time encoding of static literals all
landed in `web/request.mbt`, `web/app.mbt`, and `router/pattern.mbt`, pinned by
`web/canonicalization_test.mbt` and `web/route_semantics_test.mbt`. This document
stays as the record of the policy and the test matrix.

## 1. Problem

Route matching compares the **raw** request path, while captures are
**percent-decoded** afterwards. The two layers therefore disagree about what
resource a request names:

```
GET /users/%6De   ->  matches GET /users/{id} with id = "me"
                      does NOT match the static GET /users/me
```

`%6D` is `m`. A client, cache, WAF, reverse proxy, or authorization middleware
that reads `/users/me` sees one resource; Shanhai routes the encoded spelling to
a different handler. The same gap makes a static route with a non-ASCII literal
unreachable:

```
route  /café
request /caf%C3%A9  ->  404
```

Related capture-level defects confirmed by probes:

| Input | Current result | Desired |
|---|---|---|
| `/users/a%2Fb` on `/users/{id}` | `id = "a/b"` | 400 |
| `/users/%00` on `/users/{id}` | `id = "\0"` | 400 |
| `/users/%zz` on `/users/{id}` | 404 (decode fails => non-match) | 400 |
| `/users/%C3` (truncated UTF-8) | 404 | 400 |
| `/a/%2e%2e/b` | no match | 400 (dot segment) |

Measured evidence: probes in `probe_route_test.mbt` (`/users/%6De` returns
`"dynamic"`), `probe_alias_test.mbt` (`/café` + `/caf%C3%A9` returns
`"not found"`). Both fail against `main` at `54ca55f`.

## 2. Failure modes if unchanged

1. **Authorization bypass / route confusion.** A guard or middleware that keys
   on `req.path()` sees the encoded spelling; the handler sees the decoded
   capture. Any policy that differs by path spelling can be steered to a more
   permissive route.
2. **Cache and proxy disagreement.** Two spellings of one resource produce two
   different handler responses; caches, rate limiters, and logs disagree.
3. **Injection surface.** A single-segment capture can contain `/`, `\`, NUL,
   or C0 controls after decoding; handlers that build filesystem paths, SQL,
   logs, or headers from it are exposed.
4. **Silent 404s for valid routes.** Any route literal with non-ASCII, space, or
   another character clients must encode can never be reached.

## 3. Policy (the decisions this design fixes)

| Question | Decision | Rationale |
|---|---|---|
| When to decode | Exactly once, per segment, before matching | One canonical form for routing, guards, middleware, logging |
| Which escapes to decode | Only unreserved `ALPHA / DIGIT / - . _ ~`; uppercase remaining `%XX` | RFC 3986 §6.2.2; keeps `%2F` distinguishable from `/` |
| `%2F` / `%5C` | Stay encoded in the canonical path; `Dynamic` captures that would decode to `/` or `\` are 400; `CatchAll` may contain them | A single-segment parameter must stay a single segment |
| NUL / C0 / DEL | 400 when they would appear in a capture; also 400 if raw target contains them | Header/log/filesystem injection |
| Invalid escape / invalid UTF-8 | 400, not 404 | Malformed target is a client error (RFC 3986 §2.1) |
| Dot segments (`.`, `..`, `%2e` forms) | 400 | Normalizing changes route selection silently; rejecting is the safe, explicit behavior. Proxies normalize, so a request that reaches us with dot segments is already suspect |
| Raw non-ASCII bytes in target | Keep (percent-encode canonically, after UTF-8 validation) | Real clients send raw UTF-8; both spellings must name one resource |
| Duplicate slashes `//` | Keep as an empty segment (current semantics) | Collapsing would silently change route selection; identical policy to today |
| Trailing slash | Significant, unchanged | Documented behavior |
| Case | Case-sensitive, unchanged | RFC 3986 paths are case-sensitive |

Non-goals: query canonicalization, case folding, Unicode normalization (NFC),
collapsing `//`, and trailing-slash redirects. Each would change which route a
request means and belongs in a separate, opt-in middleware.

## 4. Design

### 4.1 Canonical path on the request

Add to `web.Request`:

```
canonical : CanonicalPath
enum CanonicalPath { Ok(String), Bad }
```

`web.Request::new` computes it from `inner.path()` once. `Request::path()`
returns the canonical string for `Ok` and the raw string for `Bad` (so a
middleware that logs before routing never panics). `Request::inner().path()`
keeps the raw bytes for drivers and `files()`.

`Request::with_params` / `with_payload` preserve the field (`{ ..self }`).

The existing HTTP/1 driver builds `web.Request::new(request, [])` **before**
reading the body to decide streaming/body_limit, so the canonical path is
available at the same point and no extra parse is added.

### 4.2 Canonicalizing the pattern literal

`Pattern::compile` canonicalizes every `Static` segment with the same encoder
used for the request: UTF-8 bytes; unreserved characters kept; everything else
percent-encoded with uppercase hex. `source` stays the user-visible text;
`match_path` compares the canonical segment against the canonical literal.

Examples: `/café` -> segment `/caf%C3%A9`; `/a b` -> `/a%20b`; `/a%2Fb` stays
`/a%2Fb`.

### 4.3 Static index key

`App::reindex` currently keys `static_index` by `pattern.source()`. Use a
precomputed `Pattern::canonical_source()` (canonical literals joined by `/`,
empty trailing segment preserved). `resolve` probes with the canonical request
path. This is the only app.mbt change needed for the index; it is mechanical.

### 4.4 Capture decoding and validation

`Pattern::match_path` takes the **canonical** path (documented contract) and
decodes each capture once:

- `Dynamic`: full percent-decode of the segment. Reject (400) if the decoded
  value contains `/`, `\`, NUL, C0, or DEL.
- `CatchAll`: full percent-decode of the remainder. Allow `/`. Reject NUL/C0/DEL.
  `%2F` in the remainder decodes to `/`; that is intentionally the same value a
  literal separator produces, because a catch-all is already multi-segment.

The matcher needs a tri-state result so a malformed capture is a **400**, not a
non-match that falls through to another route:

```
enum MatchOutcome { Matched(Array[(String, String)]), NoMatch, BadTarget }
```

`Pattern::match_path` keeps the existing `Array[...]?` API for callers that only
need existence (`Pattern::matches`), implemented over the tri-state.

### 4.5 Error propagation

Add `Resolved::BadRequest` (no message; the body is `"bad request"`). It is
returned when the canonical path is `Bad` or a candidate capture is rejected.
`lookup` must **not** fall back from `Head` to `Get` on `BadRequest` — the target
is malformed for every method.

`Resolved::is_streaming` / `body_limit` already use a wildcard arm, so the new
variant is source-compatible there. Both `App::handle` and the resolve-once
`App::handle_resolved` (19ae5e3) need one new match arm; this is the only
textual conflict with that work.

Status: 400, `Content-Type: text/plain; charset=utf-8`,
`Content-Length` as usual. The response goes through the middleware stack via
the existing synthetic-service path so CORS/security headers/logging still
apply.

### 4.6 Fast path

For the overwhelming majority of requests the target is ASCII with no `%`:
scan once; if so, `Ok(raw)` with no allocation. Only targets containing `%` or
non-ASCII bytes take the builder path.

## 5. Interaction with resolve-once (19ae5e3)

Reviewed read-only; `19ae5e3` adds `App::handle_resolved(req, resolved)` and
makes `handle` delegate. Consequences for this design:

- The `Resolved` exhaustive match moves into `handle_resolved`; add the
  `BadRequest` arm there (one place).
- The P1-4 fix (delete the unconditional OPTIONS->204 rewrite) lands inside
  `handle_resolved`'s `Found` arm instead of `handle`; no semantic conflict.
- `resolve`/`lookup` are untouched by 19ae5e3, so P0-2, P0-1-full, P1-5, and
  P1-8 apply cleanly.
- The P1-7 guard-count fix (skip the 405 scan for the `Head` probe) is
  independent of the WIP; it changes only `lookup`.

Recommended order: land 19ae5e3, then apply this design as one batch of
commits (see §7).

## 6. Test matrix

All requests are `GET` unless said otherwise; "status" is the HTTP status.

| # | Route(s) | Request | Expected |
|---|---|---|---|
| 1 | `/users/{id}`, `/users/me` | `/users/%6De` | 200 static handler (`"static"`) |
| 2 | `/users/{id}`, `/users/me` | `/users/me` | 200 static handler |
| 3 | `/users/{id}` | `/users/a%2Fb` | 400 |
| 4 | `/users/{id}` | `/users/%zz` | 400 |
| 5 | `/users/{id}` | `/users/%C3` | 400 |
| 6 | `/users/{id}` | `/users/%00` | 400 |
| 7 | `/users/{id}` | `/users/%0d%0a` | 400 |
| 8 | `/a/{x}/b` | `/a/%2e%2e/b` | 400 |
| 9 | `/café` | `/caf%C3%A9` | 200 |
| 10 | `/café` | `/café` (raw UTF-8) | 200 |
| 11 | `/a b` | `/a%20b` | 200 |
| 12 | `/admin` (guarded), `/{page}` | `/%61dmin` | 200 static handler; guard ran |
| 13 | `/files/{p:*}` | `/files/a%2Fb` | 200; `p = "a/b"` |
| 14 | `/files/{p:*}` | `/files/%252F` | 200; `p = "%2F"` (decode once) |
| 15 | `/users/{id}` | `/users/%252e%252e` | 200; `id = "%2e%2e"` (decode once) |
| 16 | `/x` guarded by `HostGuard`-style path check | `/x` | guard sees canonical path |
| 17 | `/x` | `HEAD /x` | 200; guard count 1 |
| 18 | `/x` | `OPTIONS /x` | 204 + `Allow` (unchanged) |
| 19 | `/g` | `DELETE /g` | 405 + `Allow: GET, HEAD, OPTIONS` |
| 20 | `/` | `/` | 200 (canonicalizer must not mangle root) |
| 21 | `/a/` | `/a/` | 200; `/a` still 404 |
| 22 | `/a` | `/a//b` | 404 (empty segment preserved) |
| 23 | `/a/{x}` | `/a/b?q=%2F` | 200; query untouched |
| 24 | `/a/{x}` | `/a/b` | 200; logger/middleware see `/a/b` |
| 25 | `/files/{p:*}` (files()) | `/static/a%20b.txt` | 200; file named `a b.txt` |

Executable drafts for 1–8, 13, 15, 17–19 exist in
`/home/heliliu/shanhai-route-review-probes/` (`probe_route_test.mbt`,
`probe_canonicalization_test.mbt`, `probe_guard_test.mbt`).

## 7. Rollout (one defect per commit)

1. `feat(router): canonicalize static literals at compile time` +
   `Pattern::canonical_source`.
2. `feat(web): carry a canonical path on Request` (field, accessor, fast path).
3. `fix(web): match on the canonical path and key the static index by it`.
4. `fix(router): reject malformed captures with a 400 outcome` (tri-state +
   `Resolved::BadRequest` + handle/handle_resolved arm).
5. `fix(web): reject dot segments and invalid percent escapes with 400`.
6. Regression suite: the §6 matrix, including the existing probes.

Each commit is independently testable; 1–2 are additive, 3 flips matching to
the canonical form, 4–5 turn silent non-matches into 400s.

## 8. Risks

- `web.Request::path()` changes meaning for code that used it as raw bytes:
  `files()` uses it for filesystem resolution. It decodes again in `sanitize`;
  canonicalization only decodes unreserved escapes, so the filesystem result is
  unchanged (verified by the existing `files_test.mbt` suite plus case 25).
  Drivers that need raw bytes use `inner().path()`.
- Guards that intentionally matched encoded spellings change behavior; that is
  the point of the fix and must be called out in the changelog.
- The canonical path is a `String` allocation for encoded targets only; the
  ASCII fast path adds no allocation.
