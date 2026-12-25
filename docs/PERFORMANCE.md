# Performance

These are measured numbers, not claims. Every table below names the command
that produced it; re-run that command to reproduce.

## Environment

| Item | Value |
|---|---|
| CPU | Intel(R) Core(TM) i7-10750H @ 2.60GHz, 12 logical cores |
| OS | Linux 6.18 (WSL2) |
| Toolchain | moon 0.1.20261126, moonc v1.0.0-rc1 |
| Build | `--target native --release` |

Debug builds are roughly 5x slower. Never quote debug numbers.

## Codec and router micro-benchmarks

```sh
moon build scripts/bench_harness --target native --release --target-dir _build/benchh
./_build/benchh/native/release/build/scripts/bench_harness/bench_harness.exe
```

The in-process harness uses the toolchain's monotonic elapsed timer for current
runs. Unresolved samples do not produce a rate. The timer does not expose
every native clock failure (notably a failed POSIX start). The table below
records the historical run and was not refreshed after the timer change.

| Case | ns/op | ops/sec |
|---|---|---|
| `http.parse_head` (7 headers, 234 B head) | 6,450 | 155k |
| `http.header_lookup` (case-insensitive, 3 fields) | 545 | 1.83M |
| `http.chunked_decode` (11 B body, 2 chunks) | 1,360 | 735k |
| `router.match_static` (`/api/v1/health`) | 190 | 5.3M |
| `router.match_dynamic` (`/users/{id}/posts/{rest:*}`) | 600 | 1.7M |
| `web.resolve_dynamic_24_routes` | 1,520 | 658k |
| `http.format_date` (IMF-fixdate) | 1,080 | 926k |

`app.resolve` stays at ~500 ns from 10 to 2,000 registered routes: static
routes are one hash lookup and dynamic routes are bucketed by verb and ranked
once, lazily on first lookup (`ensure_ranked`), not at registration, so a
request does not scan the table.

The parse cost of a 234-byte head is ~6.5 µs, so parsing is not the bottleneck
for any realistic service; JSON decoding and database round-trips dominate.

### Regression gate (`scripts/ci/perf_gate.py`)

```sh
python3 -m unittest discover -s scripts/ci -p perf_gate_test.py
python3 -B scripts/ci/perf_gate.py
```

The CI `benchmark (release)` job runs both. `perf_gate.py` invokes the release
harness three times (keeping the minimum ns/op per case across samples),
requires every case and route-scaling row to be present and resolved, and
checks structural ratios rather than one absolute latency: header lookup, small
chunked decode, and date formatting stay below request-head parse; static
routing stays below dynamic; the 24-route resolver stays within 25x one dynamic
match; `App::resolve` stays within a 5x plateau from 10 to 2,000 routes; and
the legacy linear scan grows within 300x across the same range. A failed ratio,
missing case, unresolved timing, or malformed report exits nonzero. The report
prints the command, MoonBit version, platform and CPU count, Python version,
per-case minima, measured-vs-threshold rows, and a PASS/FAIL conclusion. No
absolute latency budget is enforced because shared CI runners vary by host;
these ratios catch algorithmic or allocation regressions while scaling with the
machine.

Reference run (2026-12-19, Linux 6.18 x86_64, 12 logical CPUs, moon
0.1.20261126, minimum of three samples): `parse_head` 5,934; `header_lookup`
1,593; `chunked_decode` 364; `match_dynamic` 160; `match_static` 24;
`format_date` 329; `resolve_dynamic_24_routes` 607 ns/op; `App::resolve`
473/521/463/480 ns at 10/100/500/2000 routes; legacy scan
191/654/2,761/12,145 ns. These are single-machine observations, not capacity
guarantees.

## Paced HTTP/1.1 loopback latency

```sh
moon build examples/hello --target native --release --frozen --deny-warn
python3 -B scripts/load/hello_latency_smoke.py \
  _build/native/release/build/examples/hello/hello.exe
```

This runs the real `examples/hello` executable on IPv4 loopback. A separate
Python stdlib HTTP client uses one keep-alive connection for five warm-up
requests and 40 timed `GET /` requests. Starts are spaced at least 50 ms
apart, each socket operation has a two-second timeout, and an unexpected
HTTP version, status, connection policy, or body aborts the run. Both
plaintext and verified HTTPS check the actual socket identity before every
subsequent request and after each response; an implicit reconnect fails
the measurement. The JSON reports `sessions: 1`, the configured
`start_spacing_ms`, and the measured `min_observed_start_spacing_ms` across
warm-up and timed requests. The probe checks each observed start interval
against the configured minimum. Timing
starts before the request and ends after reading the body; it excludes
startup and the readiness connection. Percentiles use nearest rank, so
with 40 samples p99 is the maximum.

The JSON report includes `provenance`: the executable's SHA-256 calculated
before launch, Python harness implementation and version, kernel release,
and machine architecture. Compare the digest with `sha256sum` on the
executable to identify the measured build. The same metadata is recorded in
HTTPS modes. No executable path, hostname, or CPU quota is recorded.

| Source | Environment | Responses | P50 | P99 / max |
|---|---|---:|---:|---:|
| `f574b29`, 2026-12-18 | Linux 6.18.64 x86-64, virtual AMD EPYC 9V74; Moon 0.1.20261207 / moonc 1.0.0-rc2; CPython 3.12.16 | 40/40 | 0.580 ms | 1.585 ms |

The client and server shared one managed VM, and CPU quota was not recorded.
The historical row predates the socket-identity and observed-spacing checks.
A separate 2026-12-22 UTC run from source `27ac9fa` with the strengthened
probe verified one reused socket, all 40 timed responses, and a minimum start
interval of 50.088 ms. It observed p50 0.443 ms and p99/max 13.564 ms
(CPython 3.12.16, Linux 6.18.64 x86_64).
Executable SHA-256:
`29739bff40c18dc4cd150382e39322a9a96887e6f24d7313b9012a9b31bcd558`.
This is a single paced HTTP/1.1 smoke measurement, not a throughput ceiling,
a regression threshold, or evidence for TLS, HTTP/2, HTTP/3, or production
capacity. The sample below is a separate historical benchmark.

## Paced HTTPS loopback latency

Run from the checkout root. The HTTPS mode of the same helper verifies the
repository's localhost fixture certificate and dials only numeric IPv4 loopback.

```sh
moon build examples/https --target native --release --frozen --deny-warn -j 1
python3 -B scripts/load/hello_latency_smoke.py \
  _build/native/release/build/examples/https/https.exe --https
```

Five warm-up requests and 35 timed requests (40 total) use one verified and
reused HTTPS connection, with at least 50 ms between starts. Each response
must be persistent HTTP/1.1 200 with the exact `hello over TLS` body. Timing
runs through the full response body, excluding TLS setup in the warm-up.
P99 uses nearest rank and is the maximum at this sample size.

| Source | Negotiated protocol | Timed responses | P50 | P99 / max |
|---|---|---:|---:|---:|
| `6523e76` plus probe change, 2026-12-18 UTC | HTTP/1.1 ALPN, TLS 1.3, TLS_AES_256_GCM_SHA384 | 35/35 | 0.619 ms | 2.593 ms |

Linux 6.18.64 x86-64 managed VM, virtual AMD EPYC 9V74; Moon 0.1.20261207,
moonc 1.0.0-rc2, CPython 3.12.16 linked to OpenSSL 3.5.10. A separate startup
of the same release executable mapped the system `libssl.so.3` at the same
path as the OpenSSL 3.5.10 CLI. CPU quota was not recorded. This is a single
paced observation, not a throughput, handshake-latency or capacity claim.
The plaintext row above came from a different run with a different handler,
body and sample count; do not subtract these numbers to estimate TLS overhead.

The strengthened probe's separate 2026-12-22 UTC run from source `27ac9fa`
verified one reused TLS 1.3 / HTTP/1.1 connection
(`TLS_AES_256_GCM_SHA384`), 35 timed responses, minimum start interval
50.103 ms, p50 0.689 ms and p99/max 15.476 ms (CPython 3.12.16,
Linux 6.18.64 x86_64). Executable SHA-256:
`cfccf3315cb2f92e54294d528644549e912e112958eaab2e0d087bd7c61326fa`.
Do not extrapolate either single-run latency observation to capacity or
attribute the differences to protocol overhead.

## Fresh verified HTTPS connection phases

```sh
moon build examples/https --target native --release --frozen --deny-warn -j 1
python3 -B scripts/load/hello_latency_smoke.py \
  _build/native/release/build/examples/https/https.exe --https-fresh
```

The same HTTPS example accepts 15 serial requests on fresh, non-resumed
connections, paced at least 50 ms apart. The client verifies the fixture
certificate for `localhost` while dialing numeric IPv4 loopback. It requires
HTTP/1.1 ALPN, HTTP 200 and the exact response body on the same verified socket.
One SSL context is reused; context creation, process startup and the readiness
connection are not measured. The first timer covers TCP and verified TLS
together; the second covers the GET through completion of its body.

| Phase | Samples | Median | Maximum |
|---|---:|---:|---:|
| TCP connect + verified TLS handshake | 15 | 1.497 ms | 2.326 ms |
| GET through complete body on that socket | 15 | 0.296 ms | 0.392 ms |

Reference: `170712e` plus this probe change, 2026-12-20 UTC; Linux 6.18.64
x86-64 managed VM, virtual AMD EPYC 9V74, Moon 0.1.20261207 release build,
CPython 3.12.16 linked to OpenSSL 3.5.10. All 15 connections negotiated
TLS 1.3 with TLS_AES_256_GCM_SHA384. CPU quota was not recorded. This is a
single normal-request observation, not a p99, capacity, or throughput
estimate. Do not subtract it from the historical samples above.

## Paced verified HTTP/2 loopback latency

```sh
moon build examples/https --target native --release --frozen --deny-warn -j 1
python3 -B scripts/load/hello_latency_smoke.py \
  _build/native/release/build/examples/https/https.exe --https-h2
```

A separate Node client verifies the localhost fixture certificate over IPv4
loopback and requires h2 ALPN. After one successful warm-up GET, it sends
15 serial GETs at least 50 ms apart, with one outstanding request at a time.
Each stream must return 200 and the exact `hello over TLS` body on the same
session. Timings start at request submission and end at receipt of response
headers or completion of the body; startup, warm-up and TLS setup are excluded.

| Phase | Samples | Median | Maximum |
|---|---:|---:|---:|
| GET to response headers | 15 | 0.862 ms | 1.196 ms |
| GET to complete body | 15 | 1.012 ms | 1.574 ms |

Reference: `46ac4d5` plus this probe change, 2026-12-20 UTC; Linux 6.18.64
x86-64, Moon 0.1.20261207 release build, Node v24.24.0 linked to OpenSSL
3.5.10. The session negotiated TLS 1.3 and TLS_AES_256_GCM_SHA384. This is
one paced observation, not a p99, throughput, multiplexing, or capacity
measurement. Do not use it to compare HTTP versions against the other runs.

## Matched paced HTTPS HTTP/1.1 and HTTP/2 loopback observation

```sh
moon build examples/https --target native --release --frozen --deny-warn -j 1
node --test scripts/load/test_hello_https_paired.cjs
python3 -B scripts/load/hello_latency_smoke.py \
  _build/native/release/build/examples/https/https.exe --https-paired
```

This optional paired probe runs a single HTTPS example process and one Node
client runtime. One verified HTTP/1.1 keep-alive Agent socket and one verified
HTTP/2 session dial IPv4 loopback, validate the same certificate for localhost,
and negotiate the same TLS parameters. After one warm-up for each protocol,
eight pairs of serial GETs alternate which protocol is first (four pairs each).
Every request start is separated by at least 50 ms across both protocols;
only one request is outstanding. Each response must be HTTP 200 and the exact
`hello over TLS` body on its original socket/session. The timer runs from
request submission to complete body, excluding setup and warm-up.

| Local observation | Samples | Median | Minimum | Maximum |
|---|---:|---:|---:|---:|
| HTTP/1.1 completion | 8 | 2.289 ms | 1.495 ms | 3.454 ms |
| HTTP/2 completion | 8 | 1.608 ms | 1.209 ms | 5.280 ms |
| Within-pair H2 minus H1 | 8 | -0.191 ms | -1.910 ms | 2.882 ms |

Reference: source `00d5d32` plus this probe, 2026-12-22 UTC; Linux 6.18.64
x86_64, Moon 0.1.20261207 release build, Node v24.24.0 linked to OpenSSL
3.5.10; both connections negotiated TLS 1.3 / TLS_AES_256_GCM_SHA384.
Minimum observed start interval: 50.095 ms. Executable SHA-256:
`cfccf3315cb2f92e54294d528644549e912e112958eaab2e0d087bd7c61326fa`.
The paired difference median is computed from each raw matched pair, not
by subtracting the independently summarized medians. The results are only
a small, paced local observation of two client implementations and two
connections. They do not isolate protocol overhead, demonstrate relative
production performance, estimate tail latency or imply throughput/capacity.

## Paced verified HTTP/3 loopback latency

```sh
moon build examples/h3 --target native --release --frozen --deny-warn -j 1 --target-dir _build/h3_example
SHANHAI_QUICHE_LIB=/absolute/path/to/libquiche.so SHANHAI_H3_ALLOW_SKIP=0 \
  python3 -B scripts/load/h3_smoke.py --verified-paced-get-only
```

This opt-in observation uses the same independent aioquic client and temporary
CA as the HTTP/3 smoke test. One warm-up and 12 timed GETs reuse one
authenticated QUIC connection on IPv4 loopback. Each GET must finish with
HTTP 200 and the exact response bytes before the next starts; the start
interval is at least 50 ms. The probe checks successive client stream IDs and
one completed server outcome per GET. The JSON report records measured pacing,
the response-completion median and maximum, and executable/client provenance.
The timing excludes connection setup and the warm-up. It is not a throughput
test and cannot be compared directly with the separate HTTP/1.1 or HTTP/2
observations.

Reference observation (2026-12-22 UTC, Linux 6.18.64 x86_64, Python
3.12.16, aioquic 1.9.3, native frozen release): 12 timed GETs,
minimum start spacing 50.422 ms, response-completion median 4.840 ms
and maximum 168.226 ms. Executable SHA-256:
`39d2e974c12c012c24d03924fc6283b99e7195d63c1ce704aa3871284b474421`.
This single small observation does not establish tail latency or capacity.

## Matched paced HTTPS/2 and HTTP/3 loopback observation

```sh
moon build examples/h3 --target native --release --frozen --deny-warn -j 1 --target-dir _build/h3_example
SHANHAI_QUICHE_LIB=/absolute/path/to/libquiche.so \
  python3 -B scripts/load/h23_paired_latency.py
```

This optional local observation needs a C compiler, pkg-config, and a
system libcurl built with HTTP/2 and HTTP/3. They are probe tools, not
Shanhai dependencies. The current script waits for the managed HTTPS/H3
listener to report its bound port. One libcurl process uses two handles,
one per protocol, with the same loopback origin, temporary CA and
certificate. Both require certificate and hostname verification and check HTTP 200, the negotiated HTTP version, and the exact same body.
Each handle warms once, then eight serial pairs alternate which protocol
goes first. The probe waits at least 50 ms from the previous outgoing
request-header callback using a monotonic clock, checks the actual gap,
and verifies zero new connections and the same handle-local connection
ID on every timed transfer. The timer covers the header-send callback to
complete response, not connection setup or warm-up.

### Historical legacy dual-listener observation

This run used the old example: separate TLS/TCP and H3/UDP listeners
owned by one process, with the same application payload, port and certificate.
It did not use the new managed combined listener.

Reference: source `87625ac`, 2026-12-23T09:14:04Z, Linux 6.18.64
x86_64, Moon 0.1.20261207 frozen native release, libcurl 8.14.1 /
OpenSSL 3.5.10, nghttp2 1.64.0, nghttp3 1.8.0. The measured minimum
request-header start gap was 50.303887 ms. Each handle's local connection ID
was 0. Executable SHA-256:
`a102c5e213a6e6447b0406f0f6cfdcaaaf0747f50ea6e04beaa00108cc6280a8`.
The temporary leaf SHA-256 was `c3ccd2897924bfba4bfe12b34e32b8bc61b5bc3c0e35e19cbc00fd51d34ba47c`;
the libquiche SHA-256 was `4373e55815edea461c85665fe018b1f1aed2a9951203c259372ee479e7ac0d0d`.

| Pair | First | H2 completion (ns) | H3 completion (ns) |
|---:|:---|---:|---:|
| 1 | H2 | 401257 | 20038634 |
| 2 | H3 | 268607 | 17734325 |
| 3 | H2 | 395795 | 18868150 |
| 4 | H3 | 441181 | 19943958 |
| 5 | H2 | 353512 | 21303917 |
| 6 | H3 | 1120766 | 19264685 |
| 7 | H2 | 921150 | 21661461 |
| 8 | H3 | 517503 | 19662807 |

An earlier curl CLI attempt was excluded: its transfer rate left a
44.063 ms actual request-header gap, below the 50 ms requirement.
The paired observations used a different pacing mechanism, not a rerun
of that CLI launch.

### Managed combined-listener observation

Reference: source `268f856`, 2026-12-23T09:16:22Z, same OS,
Moon and libcurl versions above. This run used the published managed
listener and its bound-port readiness notification. The measured minimum
header-send gap was 50.344316 ms. The local connection ID stayed 0
for each handle. Executable SHA-256:
`a19e8f2ea8af3cfa2339f519755c6407e25f9836705867ab9cacfd07bcbb7075`.
The temporary leaf SHA-256 was
`a55801968b222e5bdfae41caecbc2737dbe823953bd374b9394b9e7ee7419a6c`;
the libquiche binary was unchanged.

| Pair | First | H2 completion (ns) | H3 completion (ns) |
|---:|:---|---:|---:|
| 1 | H2 | 2930198 | 17362052 |
| 2 | H3 | 307244 | 36156529 |
| 3 | H2 | 510123 | 23231066 |
| 4 | H3 | 750654 | 22585792 |
| 5 | H2 | 536533 | 20971218 |
| 6 | H3 | 7857792 | 20621611 |
| 7 | H2 | 764459 | 19772186 |
| 8 | H3 | 304480 | 23425163 |

The current script prints all raw gaps and completion times.

Each observation describes only its fixture, local environment, and the
two concrete protocol implementations inside libcurl and the listener.
They do not isolate protocol overhead, rank deployments, estimate tail
latency, or measure throughput or capacity.

## Valid HTTP request-head interoperability

```sh
moon build scripts/response_head_probe --target native --frozen --deny-warn
python3 -B scripts/check_request_heads.py \
  _build/native/debug/build/scripts/response_head_probe/response_head_probe.exe
```

The request-mode probe compares six ordinary origin-form HTTP/1.x heads
against Python's `BaseHTTPRequestHandler.parse_request` using an in-memory
stream. It checks exact method and raw target (including percent escapes
and query), version, ordered headers with field-name case and surrounding
space/tab normalized, and the byte boundary after the head. Repeated Accept
fields stay separate. The form POST includes a body suffix only to verify
the boundary; the checker does not read body framing or normalize paths.

## Valid HTTP response-head interoperability

```sh
moon build scripts/response_head_probe --target native --frozen --deny-warn
python3 -B scripts/check_response_heads.py \
  _build/native/debug/build/scripts/response_head_probe/response_head_probe.exe
```

The offline checker compares six ordinary HTTP/1.x heads against Python
`http.client.HTTPResponse` reading from memory. It checks numeric version
and status, every header in order after normalizing field-name case and
surrounding space or tab, and the exact byte boundary after the empty
line. Repeated Link and Set-Cookie fields stay separate. The corpus also
covers Location, ETag, Content-Range and a blank custom field. Reason
phrases are deliberately outside the comparison because Shanhai does not
retain them. Any body bytes only check the head boundary; this is not a
body framing or network test.

## Valid HPACK header-block interoperability

```sh
moon build scripts/hpack_probe --target native --frozen --deny-warn
python3 -B scripts/check_hpack_positive.py \
  _build/native/debug/build/scripts/hpack_probe/hpack_probe.exe
```

To check the same corpus against the pure Wasm-GC codec, put `moonrun` on
PATH. The independent reference still runs natively; neither side uses sockets.

```sh
moon build scripts/hpack_probe --target wasm-gc --release --frozen --deny-warn
python3 -B scripts/check_hpack_positive.py \
  _build/wasm-gc/release/build/scripts/hpack_probe/hpack_probe.wasm
```

This optional offline check uses a C compiler, pkg-config and installed
libnghttp2 headers/library; they are not framework dependencies. Four small,
ordinary request header blocks include a repeated request, repeated metadata
names, and subsequent paths on the same origin. A persistent nghttp2 deflater
and a persistent Shanhai decoder compare every ordered field. The check
confirms a normal indexed reference to the preceding dynamic authority using
nghttp2's table API. Conversely, an independent persistent nghttp2 inflater
decodes Shanhai's stateless encoder output to the exact same field lists.
The check is about decoded fields, not identical compression bytes,
throughput, or handling of invalid traffic. Verified with nghttp2 1.64.0.

## Valid WebSocket frame interoperability

```sh
moon build scripts/ws_frame_probe --target native --frozen --deny-warn
python3 -B scripts/check_ws_frames.py \
  _build/native/debug/build/scripts/ws_frame_probe/ws_frame_probe.exe
```

This optional offline checker uses the independent Python `websockets`
package (verified with 16.0), not a Shanhai runtime dependency. Six ordinary
frames include masked client text split inside a UTF-8 character, a Ping
between fragments, the matching unmasked Pong, an unmasked binary payload,
and a normal close with a UTF-8 reason. Both directions verify exact decoded
frame fields and complete consumption, then check the rejoined text and
close code/reason. Wire mask values are not compared. This is a frame
codec check, not a connection state-machine or load test.

## HTTP/2 SSE cursor replay

```sh
moon build server/sse_interop --target native --release --frozen --deny-warn -j 1
_build/native/release/build/server/sse_interop/sse_interop.exe --h2-resume
```

Independent Node h2c on the owned loopback listener verifies exact UTF-8
first-batch and resumed event bytes, clean END_STREAM on streams 1, 3 and 5,
and a subsequent successful GET on the same session. This is an ordinary
protocol/application contract check; no latency or capacity claim.

## Paced finite SSE loopback latency

```sh
moon build server/sse_interop --target native --release --frozen --deny-warn -j 1
_build/native/release/build/server/sse_interop/sse_interop.exe --paced-timeline
```

A separate Python stdlib HTTP client uses one established IPv4 loopback
connection for one warm-up and 12 timed HTTP/1.1 GETs, starting at least
50 ms apart. It requires 200, chunked framing, the SSE media type, and the
same socket throughout. The first milestone is the complete
`data: ready` event including its blank-line delimiter. The second is the
matching final comment and decoded HTTP body completion, not socket EOF.
Both intervals start just before the request; neither includes TCP setup.

| Phase | Samples | Median | Maximum |
|---|---:|---:|---:|
| First complete SSE event | 12 | 0.465 ms | 0.851 ms |
| Complete HTTP body | 12 | 0.480 ms | 0.875 ms |

Reference: `5f8caa8` plus this probe, 2026-12-20 UTC; Linux 6.18.64
x86-64, Moon 0.1.20261207 release build, CPython 3.12.16. The fixture
immediately emits both pieces; buffering can make the two readings nearly
coincide. This does not measure packet arrival, long-lived subscriptions,
throughput, or production capacity, and sets no pass/fail latency threshold.

## HTTP/2 client loopback coverage

The default Client coverage is measured by the hosted coverage job through
`scripts/load/client_default_loopback.py --coverage` (Node multiplexing,
upload, and proxy fixtures plus deterministic unit and loopback tests). As of
2026-12-19 it measures `client` at 81.0% in `coverage-baseline.txt` (81.48% in
the full summary, 2081/2554 points), and `client` is included in the 80%
absolute gate (`scripts/ci/coverage-absolute.txt`). The older manual
`h2_sequential_smoke.py` fixture was retired on 2026-12-21: its session/pool
expectations predated default HTTP/2 multiplexing and it was not part of the
CI gates.

### Isolated HTTPS HTTP/1.1 and CONNECT cases

In a scratch checkout, clear coverage counters before each case so they do not
accumulate. Run with no fixture environment variables set before starting:

```sh
moon coverage clean
moon test client/http2_verified_tls_wbtest.mbt --target native --deny-warn -j 2 --enable-coverage
moon coverage report -f full_summary

moon coverage clean
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --alpn http/1.1 --coverage
moon coverage report -f full_summary

moon coverage clean
python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --proxy --coverage
moon coverage report -f full_summary
```

At `37a770a` plus the harness instrumentation option, summing covered / total
instrumented points across `client/*.mbt` rows gave:

| Same focused test file | Covered / total |
|---|---:|
| No independent peer enabled | 112 / 1554 |
| Independent HTTPS HTTP/1.1 ALPN peer | 436 / 1554 |
| Independent HTTP CONNECT proxy to verified HTTPS/2 origin | 362 / 1554 |

Each run reported 8/8; peer-specific tests in the file are conditional. The
live runs also verified the selected protocol or the tunneled HTTP/2 response
and peer-observed close. These counts isolate each run, overlap, and must
not be added to each other or to the full-suite measurement. They do not
change the coverage baseline or establish a new threshold.

## Default verified client response-body deadline

```sh
python3 -B scripts/load/client_body_deadline_smoke.py
```

This is a reliability witness, not a latency benchmark. The default
`Client::send` uses a temporary trusted localhost CA and an independent
Node.js HTTPS/1.1-only peer and HTTPS/2-only peer. On each connection it
makes three ordinary serial GETs: warm the connection, read a catalog
response with a 400 ms per-attempt deadline, then request a recovery
receipt. The middle response declares a five-byte representation, writes
`bo` and schedules the finite final `oks` chunk 700 ms later. It is not
an indefinite stream, and no peer load or overlap is required.

The test requires the typed `ClientError::Timeout`, not an I/O error or
partial successful response. The independent peer's receipt records exactly
one timed request, its two-byte prefix write, and the observed cleanup:

| Local transport | Timed requests | Peer cleanup | Recovery receipt |
|---|---:|---|---|
| Verified HTTP/1.1 | 1 | Timed socket closed | Exact body on a fresh socket |
| Verified HTTP/2 | 1 | Stream 3 reset with CANCEL | Exact body on stream 5 of the warmed session |

Reference: source `68bff90` plus this witness, 2026-12-25 UTC; Linux
6.18.64 x86-64 managed VM, Moon 0.1.20261207 / moonc 1.0.0-rc2 native
test build, Node v24.24.0, CPython 3.12.16. All six GETs were observed.
The process writes the JSON receipt only after both sequences match;
a conditionally skipped Moon test cannot pass the wrapper. The client
prints elapsed time as a diagnostic, with no narrow timing threshold.
This confirms deadline propagation and connection ownership for this
finite delayed-response case only, not service capacity, throughput,
a latency percentile, or a general performance threshold.

## SQLite receipt reads through an isolated worker

How much time does the [reservation example](../examples/sqlite_isolated_write/README.md)
take to confirm an already committed receipt? This probe compares two real
HTTP/1.1 GETs: the event loop answers `/availability` directly, while
`/reservations/observed-1` starts a child, opens SQLite read-only, reads one
indexed row and returns its receipt. Run on Linux from the checkout root:

```sh
moon build examples/sqlite_isolated_write --target native --release --frozen --deny-warn -j 1
python3 -B -m unittest discover -s scripts/load -p test_sqlite_receipt_latency.py
python3 -B scripts/load/sqlite_receipt_latency.py \
  _build/native/release/build/examples/sqlite_isolated_write/sqlite_isolated_write.exe
```

One untimed POST seeds a disposable database. After warming each route once,
eight serial pairs alternate which GET goes first on the **same socket**,
at least 50 ms between request starts. The timer runs from request submission
through the complete body. The probe checks HTTP/1.1 status, persistence,
length, exact bytes and the receipt's `no-store` policy. An independent
SQLite reader verifies that stock and receipts did not change across the GETs.

| End-to-end observation | Median | Min | Max |
|---|---:|---:|---:|
| In-process availability | 0.551 ms | 0.478 ms | 3.183 ms |
| Isolated SQLite receipt | 6.634 ms | 4.561 ms | 8.077 ms |
| Within-pair receipt minus availability | 5.259 ms | 3.589 ms | 7.577 ms |

Observed 2026-12-24 06:47 UTC on source `3178d8c` plus the probe,
Linux 6.18.64 x86_64, virtual AMD EPYC 9V74, Moon 0.1.20261207 /
moonc rc2+ca74ebe6d, CPython 3.12.16. A trigger on the **untimed seed**
recorded SQLite 3.46.1 inside the write worker; Python used SQLite 3.55.0.
Minimum observed start interval: 50.129 ms. Release binary SHA-256:
`33d1c506340c40bb6a7719ed425935f8be646861f1a09e3fcd4ffb9003a212ee`.
The command prints all eight raw pairs. The difference includes the dynamic
route, process startup, database access, IPC and different response bodies;
it is not a measurement of `fork` or SQL alone. Nothing here measures writes
under contention, throughput, concurrent users or tail latency.

## End-to-end throughput

```sh
moon build examples/hello --target native --release --frozen --deny-warn
python3 scripts/load/bench_e2e.py \
  --binary _build/native/release/build/examples/hello/hello.exe \
  --duration 3
```

Measured 2026-12-18 on Linux 6.18.58.1-microsoft-standard-WSL2 x86-64
(12 logical CPUs), using the repository toolchain and CPython 3.12. The
hello example serves `GET /` with keep-alive on one process:

| Concurrency | requests | requests/sec | p50 | p99 | server CPU ms/req |
|---|---:|---:|---:|---:|---:|
| 1 | 4614 | 1,538 | 0.522 ms | 2.159 ms | 0.141 |
| 8 | 10402 | 3,464 | 1.913 ms | 8.172 ms | 0.137 |
| 64 | 9718 | 3,207 | 17.110 ms | 59.160 ms | 0.200 |

**Read these numbers carefully.** The client is a closed-loop Python process
sharing the machine with the server, and the server runs one single-threaded
task. `server CPU ms/req` is measured from `/proc/<pid>/stat` and is the
honest capacity signal: at roughly 0.14 ms of CPU per request a core could
serve about 7,000 requests per second. The request rate above is bounded by
the Python client, not by Shanhai. For real capacity numbers, drive the
server with `wrk`, `h2load`, or several client processes on separate machines,
and run several server processes behind `SO_REUSEPORT` (`Config::reuse_port`).
This is a single local measurement, not a capacity guarantee or regression
threshold.

## Memory per idle connection

```sh
python3 scripts/load/mem_idle.py \
  --binary _build/bench_hello/native/release/build/examples/hello/hello.exe \
  --counts 0,100,1000
```

Measured 2026-12-18 in the same environment as the throughput table above.

| Connections | RSS | bytes/connection |
|---|---|---|
| 0 (baseline) | 2,708 KiB | — |
| 100 keep-alive | 5,208 KiB | 25,600 |
| 1000 keep-alive | 28,036 KiB | 25,936 |
| 1000 silent (no request yet) | 7,928 KiB | 5,345 |

A connection that has completed a request and is waiting for the next one
costs about 26 KiB: the 16 KiB `Connection` read buffer plus per-connection
runtime state. This is linear and stable from 100 to 1000 connections, so
`max_connections = 1024` bounds memory at roughly 28 MiB of connection state.
A socket that has not sent a byte costs about 5.3 KiB, because the sniffer
holds only the preface buffer until the protocol is known.

## Budgets

| Metric | Target | Status |
|---|---|---|
| Head parse | < 5 µs | not met at 6.5 µs on this machine (was 3 µs on the reference machine; toolchain and hardware differ) |
| Router match | < 1 µs | met (0.19–0.60 µs) |
| Server CPU per hello request | < 0.5 ms | met (0.13 ms) |
| Memory per idle connection | < 32 KiB | met (26 KiB) |
| Requests/sec, hello, 1 core | > 50k | **not measured** — needs a non-blocking client; the Python harness caps out near 2.2k |

The 50k req/s target is deliberately left unclaimed rather than extrapolated
from CPU time: a closed-loop client and a single-threaded server cannot show
it, and quoting a synthesized number would be dishonest.

## Known costs, and why they are acceptable or not

| Cost | Where | Verdict |
|---|---|---|
| `Connection::available()` copying the unconsumed bytes | `server/conn.mbt` | No longer a cost: it returns a zero-copy `BytesView` over the connection buffer (`FixedArray::unsafe_reinterpret_as_bytes(...).unsafe_view(...)`). Only `consume()` compacts, once per ~16 KiB consumed. |
| `routes.copy()` per registration | `web/app.mbt` | Startup cost only; 500 routes register in ~2 ms. |
| One `Service` + closure per middleware per request | `web/app.mbt` `run_layer` | Acceptable for <10 layers; each is a small allocation. |
| Whole file read into memory for a full-body response | `files/static.mbt` | Only below `FilesConfig::stream_threshold` (default 1 MiB); a body over the threshold, and a single range over it, are streamed in 64 KiB chunks. The former "known gap" is closed. |
| Plaintext copied socket → TLS BIO → handler | `server/tls_transport.mbt` | 2–3 copies per read. Acceptable now; batching would help. |

## A note on `moon test` and examples

In a source checkout, `moon test --target native` can discover example
packages and compile their code for test drivers. Tests can call package code,
but the driver does not invoke the executable's `main`, so it does not
start the hello server. `.moonignore` omits the examples from the published
package; it does not remove them from local test discovery.
Tests that explicitly start a listener still exercise a live server.

Run the documentation snippet tests or an example explicitly, depending on
whether you want an in-process check or a live server:

```sh
moon test examples/doc_snippets --target native
moon run examples/hello --target native
```

The second command starts a server. In another terminal, run
`curl http://127.0.0.1:8080/` with the default configuration to verify the
live listener, then stop the server.

## SSE valid-stream chunk boundaries

The in-process decoder check feeds the same complete 79-byte catalog stream in
two pieces at every byte offset, including both empty-piece cases and the
boundaries inside UTF-8 and CRLF. Each split must produce the same two events,
with multiline data and the inherited event ID. The Python standard-library
reference independently checks the same bytes and expected tuples as a whole
stream, using universal newline decoding. It is a fixture-specific reference,
not a general SSE client.

```sh
python3 scripts/check_sse_chunk_fixture.py
moon test --package lztxwd6666/shanhai-web/sse --file chunk_boundaries_test.mbt --target native --frozen --deny-warn -j 1
moon test --package lztxwd6666/shanhai-web/sse --file chunk_boundaries_test.mbt --target wasm --frozen --deny-warn -j 1
```

The existing native SSE example independently serves the same catalog event
data over HTTP/1.1 on an ephemeral loopback port. Python's `http.client`
checks chunked framing and exact decoded bytes with 128-byte and 3-byte
application reads on separate connections, then checks resume from the first
event ID on a third connection. The live example assigns a distinct ID to both
events for resume; the offline parser fixture checks inherited IDs instead.
Read sizes do not control TCP packet boundaries.

```sh
moon run server/sse_interop --target native --frozen
```

These checks cover a fixed valid example, not a fuzz campaign, broad protocol
conformance, a coverage percentage, or a speed claim.

## Multipart valid-stream partitions

An in-process TestKit POST route calls the public streaming multipart extractor
with a fixed 193-byte upload at all 194 two-piece splits. It verifies the
order and exact data of a UTF-8 form field and a text file, including the
filename, media type and trailing CRLF. Python's standard-library MIME
parser independently checks those same bytes and expected parts as a whole.
The native fixture starts a separate IPv4 loopback listener. Python sends
that same body in one ordinary fixed-length HTTP/1.1 POST and checks the exact
success response. The native route checks both parts before accepting. Only
the in-process test varies partitions; the live request makes no claim about
transport read boundaries. These are evidence for one valid fixture, not
general multipart conformance, fuzz coverage or throughput.

```sh
python3 -B scripts/check_multipart_fixture.py
moon run server/multipart_interop --target native --frozen --deny-warn
moon test --package lztxwd6666/shanhai-web/testkit --file multipart_partitions_test.mbt --target native --frozen --deny-warn -j 1
moon test --package lztxwd6666/shanhai-web/testkit --file multipart_partitions_test.mbt --target wasm --frozen --deny-warn -j 1
```

## Valid HTTP chunked-body interoperability

```sh
moon build scripts/chunked_body_probe --target native --frozen --deny-warn
python3 -B scripts/check_chunked_bodies.py \
  _build/native/debug/build/scripts/chunked_body_probe/chunked_body_probe.exe
```

The offline checker compares five complete, ordinary chunked HTTP/1.1
bodies with Python's `http.client.HTTPResponse` reading from memory.
The corpus includes an empty body, multiple UTF-8 chunks, uppercase hex
sizes, a normal chunk extension, and a declared trailer. The comparison
checks exact decoded text bytes and the consumed boundary after the
terminal section. An ordinary following response head stays unread; this
does not exercise a connection or pipelining, interpret extensions or
trailer values, or measure partial reads or performance.

## Valid Set-Cookie interoperability

```sh
moon build scripts/set_cookie_probe --target native --frozen --deny-warn
python3 -B scripts/check_set_cookies.py \
  _build/native/debug/build/scripts/set_cookie_probe/set_cookie_probe.exe
```

The offline checker compares five ordinary preference cookies against
Python's `http.cookies.SimpleCookie`, first on the original field values and
then on Shanhai's serialized values. It checks names, values and explicit
paths, plus Domain, raw Expires text, decimal Max-Age, Secure, HttpOnly and
canonical SameSite where present. This compares header metadata only, not
browser behavior, storage, request routing, or expiry at runtime.

## Separate provider-backed HTTP/3 coverage witness

All four independent witnesses below can be reproduced with one command from
a committed checkout. It archives the chosen revision separately for each
scenario, creates private localhost certificates, verifies provider versions
and exact peer receipts, and keeps the four reports and logs separate.
It never clears the developer checkout's coverage data.

```sh
python3 -B scripts/check_h3_provider_coverage.py \
  --revision HEAD --quiche-lib /absolute/path/to/libquiche.so \
  --output /absolute/path/to/new-h3-report-directory
```

Use Python 3.12 with the existing aioquic 1.9.3 test dependency and the
installed MoonBit toolchain. The output directory must not already exist.
On success, `manifest.json` records the exact commit/tree, tool/provider
versions, provider digest, and individual report totals and digests. A
missing peer receipt, missing or inconsistent trace, non-1/1 test result,
or wrong provider version fails the command. The manifest is written only
after all four pass; it is not a merged report or a broad coverage gate.

Observed on exact `cd2dba9` on 2026-12-23, the runner produced four
independently reconciled reports: root 913/11678, streamed form 1120/11678,
grouped response 950/11678, and preferences 1013/11678.

A focused, instrumented native test performs one ordinary verified HTTP/3 GET on an
owned IPv4 loopback socket. The test binds the ephemeral UDP listener once,
uses the same bound H3 driver as `run_h3`, and waits for its normal drain.
The independent aioquic peer verifies the trusted localhost certificate,
exact HTTP/3 status 200 and body `hello over h3`; the server observer sees
exactly one completed GET. This is not a startup-wrapper test, throughput
benchmark, or native libquiche coverage measurement.

In a **fresh disposable checkout** (not one containing a broad coverage
report), use the existing libquiche 0.30.1 and Python aioquic 1.9.3
test dependencies, with `SHANHAI_QUICHE_LIB` pointing to that library and
`python3` resolving to the environment containing aioquic. No provider
install is performed by the test.

```sh
export SHANHAI_H3_COVERAGE_CERT_DIR="$(mktemp -d)"
trap 'rm -rf "$SHANHAI_H3_COVERAGE_CERT_DIR"' EXIT
python3 -B - <<'PY'
import ctypes, os, sys
from importlib.metadata import version
from pathlib import Path
lib = ctypes.CDLL(os.environ["SHANHAI_QUICHE_LIB"])
lib.quiche_version.restype = ctypes.c_char_p
assert lib.quiche_version() == b"0.30.1"
assert version("aioquic") == "1.9.3"
sys.path.insert(0, "scripts/load")
from h3_smoke import make_fixtures
make_fixtures(Path(os.environ["SHANHAI_H3_COVERAGE_CERT_DIR"]))
PY
moon test server/h3_provider_coverage_wbtest.mbt --filter "provider-backed authenticated HTTP3 root coverage" --target native --enable-coverage --frozen --deny-warn
moon coverage report -f full_summary > h3-provider-coverage.txt
```

Require the successful independent peer receipt and the actual 1/1 native
test. Missing opt-in environment leaves this test dormant in generic suites;
that does not count as provider verification. Keep this report separate from
the broad native coverage gates; a different run exercises different code.

Observed 2026-12-23 on source base `36668b4` with this test, Moon 0.1.20261207, moonc rc2+ca74ebe6d, Python
3.12.16, aioquic 1.9.3 and libquiche 0.30.1, the focused test passed
and its fresh report reconciled to 913/11678 instrumented points. Selected
direct-source rows:

| Source | Covered/total points |
|---|---:|
| `quic/lib.mbt` | 91/208 |
| `quic/udp.mbt` | 36/73 |
| `server/h3.mbt` | 188/344 |
| `server/h3_drain.mbt` | 2/35 |
| `server/h3_inbound.mbt` | 7/95 |
| `server/h3_continue.mbt` | 7/47 |
| `server/h3_outbound.mbt` | 35/52 |
| `server/h3_response.mbt` | 70/117 |

This is one positive exchange, not coverage for all QUIC or H3 branches.

### Separate streamed form POST witness

With the same provider and trust setup, a second focused test receives two
ordinary DATA writes containing a repeated UTF-8 URL-encoded field without
a Content-Length header. The handler uses `form_stream`, checks the two
decoded titles in order, and returns an exact JSON receipt. The independent
peer requires 200, JSON media type and exact bytes; the server observer
requires exactly one completed POST and the driver drains normally.

In another fresh disposable checkout, follow the certificate/provider setup
above but select the streamed case instead:

```sh
moon test server/h3_provider_coverage_wbtest.mbt --filter "provider-backed authenticated HTTP3 streamed form coverage" --target native --enable-coverage --frozen --deny-warn
moon coverage report -f full_summary > h3-provider-streamed-comparison.txt
```

Observed 2026-12-23 on source base `5139d2c` with this test and the
same toolchain/provider versions, the independent receipt and native test
passed 1/1 and the separate report reconciled to 1118/11678:

| Source | Covered/total points |
|---|---:|
| `quic/lib.mbt` | 106/208 |
| `quic/udp.mbt` | 36/73 |
| `server/h3.mbt` | 197/344 |
| `server/h3_drain.mbt` | 2/35 |
| `server/h3_inbound.mbt` | 54/95 |
| `server/h3_continue.mbt` | 11/47 |
| `server/h3_outbound.mbt` | 35/52 |
| `server/h3_response.mbt` | 70/117 |

The independent GET regression also passed 1/1 in its own clean trace
(911/11678 overall), with the same selected source-point counts as the
root-exchange table. Do not
sum the overlapping reports, or infer transport packet boundaries or
latency from the application DATA writes.

### Separate grouped streaming response witness

A third focused test registers the ordinary grouped-response route: two
application tasks write complete text records to one length-declared response
sink and both finish before `end()`. The independent aioquic peer requires
200, text/plain, declared length 11 and the exact two records in either
order. The server observer confirms exactly one completed GET, and the
provider drains normally.

Use the same provider/certificate setup in a fresh disposable checkout and
select only this case:

```sh
moon test server/h3_provider_coverage_wbtest.mbt --filter "provider-backed authenticated HTTP3 grouped response coverage" --target native --enable-coverage --frozen --deny-warn
moon coverage report -f full_summary > h3-provider-grouped-response.txt
```

Observed 2026-12-23 on source base `a80a726` with this test and the
same toolchain/provider versions, the test and independent receipt passed
1/1. The fresh separate report reconciled to 950/11678:

| Source | Covered/total points |
|---|---:|
| `quic/lib.mbt` | 91/208 |
| `quic/udp.mbt` | 36/73 |
| `server/h3.mbt` | 188/344 |
| `server/h3_drain.mbt` | 2/35 |
| `server/h3_inbound.mbt` | 7/95 |
| `server/h3_continue.mbt` | 7/47 |
| `server/h3_outbound.mbt` | 35/52 |
| `server/h3_response.mbt` | 85/117 |

The root GET and streamed form POST independently passed their existing
focused tests after this fixture refactor. The grouped result demonstrates
complete application-level writes and response completion, not wire-packet
boundaries, a fixed task order, throughput, or coverage for the full HTTP/3
implementation.

### Separate sequential preference-cookie witness

One authenticated connection performs two ordinary sequential GET requests
on successive client-initiated streams. The first returns two separate
path-scoped Set-Cookie fields and an exact initialization receipt. After
the first stream completes, the independent peer sends the two ordinary
name-value pairs as separate Cookie fields on the second stream. The
application reads both and returns the exact combined receipt. Both
responses must complete with 200 and the server observer must record the
two ordered completions before the driver drains. This is not automatic
browser cookie storage or a parallel request claim.

Use the same provider/certificate setup in a fresh disposable checkout:

```sh
moon test server/h3_provider_coverage_wbtest.mbt --filter "provider-backed authenticated HTTP3 preferences coverage" --target native --enable-coverage --frozen --deny-warn
moon coverage report -f full_summary > h3-provider-preferences.txt
```

Observed 2026-12-23 on source base `ab31d5b` with this test and the
same versions, both peer receipts and the instrumented native test passed
1/1. The fresh separate report reconciled to 1013/11678:

| Source | Covered/total points |
|---|---:|
| `quic/lib.mbt` | 91/208 |
| `quic/udp.mbt` | 36/73 |
| `server/h3.mbt` | 197/344 |
| `server/h3_drain.mbt` | 2/35 |
| `server/h3_inbound.mbt` | 7/95 |
| `server/h3_continue.mbt` | 7/47 |
| `server/h3_outbound.mbt` | 35/52 |
| `server/h3_response.mbt` | 72/117 |

The three earlier independent focused cases each passed 1/1 after this
fixture change. Their point counts are not added to this report.
