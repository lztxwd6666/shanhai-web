# Performance

These are measured numbers, not claims. Run `sh scripts/benchmark.sh` (or
`moon run scripts/bench_harness --target native --release`) to reproduce.

## Baseline — 2026-12, linux x86_64, native release

| Case | ns/op | ops/sec |
|---|---|---|
| `http.parse_head` (9 headers, 180 B head) | 3,000 | 333k |
| `http.header_lookup` (case-insensitive, 3 fields) | 165 | 6.1M |
| `http.chunked_decode` (11 B body, 2 chunks) | 360 | 2.8M |
| `router.match_dynamic` (`/users/{id}/posts/{rest:*}`) | 720 | 1.4M |
| `router.match_static` (`/api/v1/health`) | 420 | 2.4M |
| `http.format_date` (IMF-fixdate) | 380 | 2.6M |

Debug builds are ~5× slower across the board (`parse_head` 16,150 ns/op).
Never quote debug numbers.

## What these imply

A request with a 180-byte head costs about **3 µs of parsing**. At 333k
parses/sec, parsing is not the bottleneck for any realistic service; JSON
decoding and database round-trips dominate by orders of magnitude.

## Known costs, and why they are acceptable or not

| Cost | Where | Verdict |
|---|---|---|
| `Connection::available()` copies the unconsumed bytes | `server/conn.mbt:52` | Acceptable: the copy is bounded by `compact`, which drops consumed bytes once they exceed half the buffer, so it is at most one in-flight request plus one 8 KiB read — not the whole connection lifetime. A zero-copy view is not possible here: the view would have to outlive `fill()`, which mutates the buffer. |
| `routes.copy()` per registration | `web/app.mbt:58` | Acceptable: 500 routes register in 2 ms; it is a startup cost. Revisit if hot reload ever matters. |
| One `Service` + closure per middleware per request | `web/app.mbt` `run_layer` | Acceptable for <10 layers; each is a small allocation. |
| Whole file read into memory for a full-body response | `files/static.mbt` `serve_file` | Acceptable below the read-mode threshold, but a large file should stream. `Range` requests now seek (`File::at`) instead of slurping. Streaming large bodies is Phase 3. |
| Plaintext copied socket → TLS BIO → handler | `server/tls_transport.mbt` | 2-3 copies per read. Acceptable now; batching would help. |

## Budgets

| Metric | Target | Status |
|---|---|---|
| Head parse | < 5 µs | met (3 µs) |
| Router match | < 1 µs | met (0.42–0.72 µs) |
| Requests/sec, hello-world, 1 core | > 50k | not yet measured end to end |
| Memory per idle connection | < 16 KiB | not yet measured |

The end-to-end numbers (requests/sec over a real socket) are the ones that
matter and are the next thing to add to the harness; the codec numbers above
only bound the floor.

## A note on `moon test` and examples

`moon test` walks every package in the module, including `pkgtype(kind: "executable")`
ones. An example that binds a port will therefore make the suite hang instead of
failing. The examples are excluded from the published package by `.moonignore`,
but if you add one inside the module, keep it from being treated as a test
target (or run `moon test <package>` rather than the whole module).

## End-to-end numbers (pending)

The codec numbers above bound the floor, but what users care about is
requests/sec over a real socket. That needs a load generator driving
`examples/hello`, and it is the next item for the harness.
