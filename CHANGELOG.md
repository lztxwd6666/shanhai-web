# Changelog

All notable changes to Shanhai are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/), and versions follow SemVer.

## 0.5.1 — 2026-12-29

### Changed

- The repository `LICENSE` file now contains the complete Apache License 2.0
  text, with the copyright notice filled in, instead of the short license
  notice. Package metadata still declares `Apache-2.0`; there are no API or
  behavior changes.

## 0.5.0 — 2026-12-25

### Fixed

- The isolated SQLite reservation example now checks its initialized WAL
  database in a bounded read-only child before binding, rather than reporting
  availability and creating an empty database when the startup path is wrong.

- HTTP response streaming preserves cancellation after callback cleanup.
  `receive_stream` and the response phase of `exchange_stream` stop before
  further delivery, H2 flow credit or normal completion; an expired deadline
  cannot be silently converted into success.

- HTTP/2 and HTTP/3 response encoders omit application-owned hop fields named
  in Connection options across all fields, without altering HTTP/1.x, framing
  metadata or other end-to-end fields. Independently verified over the same
  authenticated loopback origin with curl and the existing QUIC provider.

- Server WebSocket connections now enforce a custom receive message cap for
  a complete uncompressed single-frame message as well as fragmented ones.
  Valid text or binary data one byte above that cap gets Close 1009 rather
  than bypassing it; default, compression and outgoing limits are unchanged.

- An already-cancelled owned WebSocket reader no longer consumes a locally
  queued message left by Ping. The next owner receives the same FIFO; active
  I/O cancellation and normal session close behavior are unchanged.

- Caller-confirmed SSE batches propagate cancellation after checkpoint or
  reset callback cleanup, before returning a normal decision or advancing
  the sequence cursor. An elapsed total deadline cannot become confirmation
  and no follow-up GET is issued from the cancelled decision.

- The checked decimal route guard recognizes both constrained and
  unconstrained single-segment captures and rejects repeated names across
  both forms. Reverse routing and actual decimal guard matching are unchanged.

- SSE consumption propagates cancellation after reader or event callback
  cleanup, before dispatching another coalesced event or returning a
  clean cursor, retry hint or successful stop. A handled deadline cannot
  silently become normal completion.

- Buffered GET/HEAD revalidation accepts well-formed UTF-8 opaque entity tags
  without Unicode normalization, rather than treating UTF-16 code units as
  wire octets. ASCII syntax is unchanged; replacement characters remain
  rejected because inbound lossily decoded bytes cannot establish identity.

- SSE response producers now preserve and propagate an original sink write
  error even after the application handled `Disconnected` and cleaned up.
  Failed event or heartbeat writes cannot report a complete response to a
  caller-owned sink; successful explicit finish and cancellation behavior
  remain unchanged.

- Buffered and streamed multipart readers recognize the opening delimiter
  only at the body start or after CRLF, ignoring ordinary MIME preamble
  text that mentions the delimiter. Existing part data and limits are
  unchanged.

- Listener address errors now explain the supported numeric IPv4 and
  bracketed IPv6 spellings, with matching generated minimal guidance.

- Owned plaintext WebSocket sessions can try one concrete opposite-family
  DNS TCP address after the first connect fails, before any Upgrade bytes.
  Both use the original port and deadline; mapped IPv6 cannot bypass
  unspecified-address checks or repeat an effective IPv4 peer. Numeric
  peers and verified WSS retain their behavior.

- SQLite `schema-diff` accepts ordinary leading-underscore table and column
  names already supported by generated models, keeping its exact replay and
  reserved-name checks.

- Shared JSON string contracts emit each enum choice once, in first-declared
  order, even when merged input lists contain duplicates. Validation and
  its allowed-choice diagnostics retain the supplied list; nullable enums
  also emit just one null.

- The live catalog's optional display metadata now varies lookup responses by
  `X-Catalog-Actor`, alongside `Accept` after media selection, including
  pre-negotiation errors through a lookup-only route layer. The emitted
  response headers describe the actual values; other routes are unchanged.

- The foreground dev command now recognizes an intact generated minimal
  layout when no starter is specified, keeping explicit profiles and Tasks
  precedence unchanged.

- SQLite pools for an empty-path temporary database now cap capacity at
  one native connection, like `:memory:`, rather than lending separate
  private databases. Named-file pool capacity is unchanged.

- Default verified HTTPS GET and HEAD accept the existing canonical bounded
  traceparent through configured CONNECT. The field is sent to the verified
  origin only; same-origin redirects retain it and cross-origin redirects
  remain disallowed.

- Server WebSocket keepalive now honors its documented two-interval Pong
  grace without replacing the same outstanding Ping. A healthy delayed
  Pong permits ordinary messages instead of an early Close 1001.

- Forward SQLite migration-copy rehearsal now prepares every final main
  view before publication. A removed table cannot leave an unreadable view
  behind even if quick_check passes; a later reviewed step may repair it.

- The CLI handler generator rejects hidden and test-only runtime output
  filenames rather than producing a registrar that cannot be linked.

- Multipart quoted field names and display filenames now decode escaped
  double quotes and literal backslashes without changing unquoted or percent
  text. Buffered and streaming extractors use the same metadata parser.

- The public raw TCP Transport adapter preserves buffered bytes beyond each
  requested read bound. Caller-owned HTTP/2 protocol detection no longer
  discards a coalesced SETTINGS frame or request following the preface.

- Default bodyless OPTIONS discovery retains its method across 301/302
  redirects instead of becoming GET, so callers can read the final Allow
  response. The existing write-method redirect policies are unchanged.

- `tasks-check` and both generated foreground dev starters accept the single
  trailing workspace-member comma written by `moon fmt`, while keeping the
  two original members pinned.

- Unified minimal starters now support non-binding `--check-config` with the
  same explicit listener profile and environment settings as startup.

- Default negotiated HTTPS GET recognizes the byte range unit
  case-insensitively, like the disk and embedded range handlers. Its bounded
  range policy and the caller's original header spelling remain unchanged.

- Returning normally from a server WebSocket handler now allows one bounded
  1000 ms cooperative grace for its Close 1000 write and peer reply rather
  than closing TCP immediately. Handler cancellation still attempts Close
  1001 only while open; its single best-effort write is bounded, and no
  second Close is sent after normal closure has started.

- Disk static file ranges accept ASCII case variants of the bytes unit,
  matching embedded assets and retaining existing range semantics.

- Default negotiated HTTPS GET accepts one positive bounded suffix byte
  range, with the existing optional strong If-Range tag, without falling
  back to the legacy transport.

- A complete declared-length HTTP/3 upload exceeding a streaming route's
  explicit body cap returns 413, not the unsupported-stream 501 fallback. The handler
  is not invoked and the completed outcome is classified as body_too_large.

- SQLite typed reads and atomic RETURNING writes reject malformed UTF-8 in
  TEXT instead of decoding replacement characters as original data. Raw row
  access remains lossy for compatibility; BLOB bytes are unchanged.

- Unified local-workspace starter quickstarts consistently use `--frozen`
  for generated check, test, preflight and run commands.

- HTTP/2 now derives missing Content-Length from a known buffered representation,
  including GET-equivalent HEAD metadata. Unknown-length streams and bodyless
  statuses remain without a derived length; rejection reasons use their actual
  byte count.

- Default negotiated HTTPS HEAD now accepts the same bounded language
  selection as GET, optionally with its matching entity tag. Localized
  metadata stays on the verified connection and returns no body.

- Server WebSocket sends now fragment ordinary messages into frames of at
  most 64 KiB. A large binary attachment or UTF-8 document no longer exceeds
  the matching owned client frame limit. Failed partial sends retire before
  releasing the writer, refusing queued data and control frames. An unsent
  local Close cancelled while waiting no longer suppresses a valid peer
  Close reply; an in-flight local Close either writes once or retires the
  transport on failure/cancellation. A cancelled queued peer Close echo
  also retires the connection without starting further writes or reporting
  the active message as successfully sent.

- SQLite writable opens reject an automatic read-only fallback instead of
  returning or pooling a session whose first write would fail.

- Buffered multipart uploads no longer interpret bare midline boundary
  tokens as part delimiters. Valid file bytes, including their trailing CRLF,
  match the streaming reader and an independent MIME parser.

- Before a buffered mutation reuses a direct verified HTTP/1.1 idle
  connection on Linux, a passive socket check can retire an already non-quiet
  lease before sending request bytes. Quiet reuse and unavailable checks
  retain their existing behavior; mutations are not replayed.

- SQLite writable opens now verify required connection settings and report
  initialization failures instead of lending downgraded sessions. A failed pool
  open consumes no slot; memory, temporary and read-only modes remain supported.

- The live bodyless OpenAPI command example now declares the
  plain-text 404 response for a missing item, separately from its empty
  204 success, and checks unchanged or updated collection state accordingly.

- Built-in dispatch request counters now use the same bounded method labels
  as wire metrics and OTLP access logs. Registered extension methods such as
  PROPFIND share `OTHER`; standard-method labels and actual trace method
  attributes are unchanged.

- The legacy client no longer pools an already closed connection after
  reading a close-delimited response body without a Connection header.
  A subsequent non-idempotent POST can use a fresh socket without replay;
  self-delimited persistent responses remain reusable.

- SQLite rejects NaN bindings before changing parameters so nullable REAL
  writes cannot silently turn a numeric error into SQL NULL.

- Errors raised by a selected representation or fallback now receive
  `Vary: Accept` at the ordinary service error boundary. App error formatters
  keep their original error and status, body, and other Vary dimensions.
  Independent nested or concurrent service calls keep isolated annotations.

- Reviewed SQLite index removal now checks main view preparation before and
  after the inverse. A view that depends on the removed index prevents publishing
  an unusable migration copy.

- SQLite execution and preparation reject embedded NUL in SQL text before
  applying any statement. A pending migration cannot record the checksum of
  a partially executed script. Bound Text and Blob data retain embedded NUL.

- Startup route checks now diagnose a closed parameter constraint that covers
  a later literal inside an otherwise matching dynamic hierarchy. Register
  the featured literal first; nonmatching literals and dispatch order are unchanged.

- Buffered HTTP/1.1 exchanges and buffered-response streaming uploads
  accept a 205 Reset Content whose chunked framing is empty. The terminal
  chunk is consumed with a zero payload allowance so the clean connection
  can be reused.

- A server WebSocket that already sent its Close now completes the normal
  handshake without emitting a second Close when the peer replies.
  Peer-initiated valid Close frames are still echoed once.

- Packaged Tasks launchers now forward an explicit listener profile to both
  startup and config preflight while retaining their credential and state handling.

- Checked whole URLs preserve existing percent escapes. Passing a named-route
  URL or an already encoded bookmark through `safe_url_href` no longer
  changes its decoded path or query values; component escaping is unchanged.

- The default negotiated HTTPS GET and HEAD accept one ETag and one
  canonical HTTP-date cache validator together. The origin evaluates
  precedence; both fields now remain on the negotiated connection rather
  than forcing a legacy HTTP/1.1 fallback.

- Bounded SSE subscriptions on direct trusted plaintext HTTP/1.1 now accept
  ordinary close-delimited 200 responses, resume completed IDs on the same
  URL, and stop after a terminal 204. The frozen one-shot and confirmed
  plaintext batch framing requirements remain unchanged.

- The live OpenAPI catalog now documents its actual 413 plain-text responses
  for JSON object, streamed batch, and form writes. Its example-specific byte
  limits are checked with valid boundary requests and unchanged collection state.

- Schema model generation now rejects compiler-reserved row type names such
  as `String`, `Int64`, and `Error` before exporting uncompilable declarations.

- The default client preserves a bodyless HEAD when following a 303 redirect.
  A metadata-only lookup can follow the link without downloading the target
  representation or consuming a response-body allowance. POST-to-GET and
  the other redirect policies are unchanged.

- OTLP cumulative histograms omit the optional sum for series that have
  recorded any negative sample, even when their net total is positive.
  Prometheus sums, local snapshots and histogram distributions are unchanged.

- Generated minimal service READMEs now render the foreground development
  command using the paired checkout path, including spaces and apostrophes,
  rather than assuming a sibling checkout named `shanhai-web`.

- The default OpenAPI builder now emits one Path Item when different HTTP
  methods name the same capture positions differently. The first selected
  declaration supplies the public path names; handler-local names do not change.

- The default host cookie jar preserves zero-age removal and the Secure flag
  when the direct HTTP/1.1 transport returns parsed cookies. Removing a
  preference no longer re-adds its replacement value.

- Owned WebSocket openings accept bodyless HTTP/1.1 informational responses
  before the final upgrade, without replay or a new deadline. The caller-owned
  first-head helper is unchanged.

- SQLite model generation now checks the declared table spelling. Passing
  a lowercase lookup for a mixed-case table no longer exports a model with
  a different name.

- An allowed CORS response that already has the same origin or credential
  grant no longer receives a second copy of that singleton field.

- Empty group index patterns now serve `/` at a prefix-free mount, including
  when reversed by name. Under `/catalog`, the same index still serves the
  bare prefix; a direct empty application route remains invalid.

- The HTTPS example now rejects incomplete `SHANHAI_SNI_*` settings during
  preflight and startup instead of silently ignoring an alternate certificate
  and key when their hostname is missing.

- The Tasks quickstart now uses the ID returned by POST instead of assuming
  ID 1, so following its update and delete examples preserves older tasks.

- The SQLite reservation example can look up a committed receipt while a
  write is waiting. Separate read and write slots each admit one child per
  server process; neither queues extra work.

- Configured HTTP forward and HTTPS CONNECT clients may try one concrete
  opposite-family address of the same DNS proxy before any request bytes.
  Numeric and explicit one-shot proxy dials remain single-attempt, and no
  application request or connected proxy is retried.

- Allow a bounded Accept on configured default HTTP forward GET/HEAD and
  buffered POST, preserving it on a bodyless same-origin receipt GET.
  Explicit one-shot/callback forwarding stays headerless; no request replay.

- Redirects that change only the capitalization of an ASCII DNS name now
  retain same-origin request metadata and the direct verified HTTP/1.1 or
  HTTP/2 connection. The negotiated pool uses the same origin identity;
  the wire authority keeps its spelling. Legacy native keys are unchanged.

- Static files answer `If-None-Match: *` with a bodyless 304 on GET and
  HEAD even when ETags are disabled; missing files still return 404.

- Corrected the template guide's advice for inserting checked URLs into
  quoted HTML attributes: use `Piece::Value`, not `Trusted`, so HTML
  character references cannot change ordinary query fields. The return
  value of `safe_url_href` has not changed.

- The managed HTTPS/HTTP/3 listener now decorates the final dispatched TCP
  response in single-app mode, just as it does for host routing. Middleware
  cache hits advertise the ready alternative, and an application-supplied
  `Alt-Svc: clear` is not accompanied by a competing advertisement.

- Streaming multipart readers no longer treat a body that ends before a
  complete closing delimiter as a successfully finished form. Buffered and
  streaming collectors both reject incomplete framing and accept an explicit
  closing-only empty form.

- SQLite table and view code generation now preserves catalog metadata when a
  connection changes its result-column naming settings. A required column is
  no longer emitted as optional in expression-name mode.

- A read-through cache call that starts with cancellation already pending no
  longer touches the backend. A cancelled hit cannot promote an LRU entry
  and displace a more recently used page.

- Finite SSE batches no longer offer an event ID larger than 8 KiB in
  UTF-8 for durable confirmation. They still deliver the event, retain the
  prior cursor and stop; an oversized starting cursor fails before dialing.

- OTLP trace export now preserves each span’s sampled bit in the numeric
  `flags` field, just as the correlated access log and outgoing trace context do.

- The live OpenAPI catalog lookup now rejects repeated `locale` values with
  the shared scalar-query contract's `422 duplicate_field` instead of using
  the first value. Its optional typed Boolean flag still uses its own 400 path.

- OpenAPI now excludes decoded dot segments, path separators and ASCII control
  characters from ordinary path-parameter schemas, matching the existing router.
  A composite identifier such as `paper/wood` is not one item capture.

- SQLite `schema-diff` preserves standard double quotes on supported column
  additions, including lowercase SQL keywords. It still verifies the exact
  catalog declaration on a disposable replay before emitting SQL.
- SQLite `schema-diff` no longer suggests a column addition when the
  intended schema also moves a collation. The generated statement must
  reproduce the target table declaration on a disposable copy.

- Multiplexed HTTPS/2 now requires the server's first frame to supply
  connection SETTINGS before making the session available to requests.

- Keep already accepted requests alive when a verified HTTP/2 peer sends GOAWAY
  and another caller opens a replacement connection. Stream cutoff and wire
  error code are no longer confused. Queued admissions and idle probes keep
  their lease until they leave; retry policy is unchanged.

- Streamed multipart uploads now distinguish unsupported media (415) from
  invalid part metadata (400) and size limits (413), just like buffered
  uploads. A transport error is no longer reported as a zero-byte overflow.

- Align SQLite schema generation with quoted native typed tables: supported
  lowercase keyword/literal identifiers can be exported and used for CRUD.
  Read-only generated views reject literal-valued labels on the bare-query
  path; alias the actual source column instead of accidentally reading a
  clock value or SQL NULL.

- The SQLite copy-only reverse-rename rehearsal now refuses to publish a
  database with foreign-key violations or a failed SQLite `quick_check(1)`,
  just like forward apply and reverse index. The source is never changed.

- SQLite typed tables no longer interpret column names such as `current_date`
  or `null` as SQL values in filters or `RETURNING`. Keyed writes now
  compare the stored key even when it has a literal-like name.

- HTTP redirects with a full URL or `//host/path` now remove literal
  `.` and `..` from the path just like relative redirects. Encoded path
  text and query values remain unchanged.

- An explicit `ws.ClientSession.abort()` now wakes a pending receive with
  `Disconnected` instead of leaving it parked until the operation deadline.
  Independent WS and verified WSS peers exercise this path without a
  WebSocket Close or a redial. The direct WS test also checks that if the
  owner aborts after sending Close 1000 but before the peer replies,
  `close_with` reports `Disconnected` without recording a peer Close.

- The HTTPS example no longer exits successfully after a fatal configuration
  or bind error. `--check-config` now checks the numeric TCP listen address
  without binding; an occupied port still fails only at ordinary startup.

- The generated Tasks starter now rejects a nonnumeric TCP host during
  `--check-config` and before opening SQLite at startup. The bind-free
  `Config::check_tcp_listener` uses the TCP listener's own address and limit checks.

- Retire each returned SQLite `Conn` wrapper without closing its reusable
  native session. Late cleanup can no longer release or close the next loan.

- Put the Tasks quickstart before maintainer fixtures, fix the Tasks watcher
  link, and link the client stability summary to its transport limits.

- Public opaque framework types now use abstract `struct` declarations
  instead of `pub struct` with only `priv` fields, clearing the current
  MoonBit `pub_struct_all_private` warning and keeping the same external API.

- Isolate the two live HTTP/2 startup test scenarios so neither consumes the
  other’s one-shot Node fixture gate.

- Give the live HTTP/1.1 reuse and HTTP/2 multiplexing counter checks
  dedicated Node listeners to avoid unrelated request counts.

- Honor a singleton If-None-Match wildcard for opted-in buffered freshness
  even when the selected representation has no ETag.

- Give newly generated Tasks projects an onboarding README with working
  commands and links for their actual paired Shanhai checkout.

- Use HTTP/2 flow control for verified default buffered uploads when idle
  connection pooling is disabled, using configured HTTPS CONNECT, or a longer
  valid legacy jar header selects the private non-multiplexed path. Preserve
  the serial peer-header and initial-stream-slot checks in the latter case.

- Keep verified HTTP/2 connection startup and idle checks from blocking
  an unrelated origin's pooled requests on the same client.

### Added

- Published to mooncakes.io as `lztxwd6666/shanhai-web` at `0.5.0`; consumers
  can depend on the registry module while source tags and checkouts remain
  available.

- A standalone linear-Wasm SSE decoder consumer example receives real HTTP
  event bytes from a Python-owned connection to an independent Node peer.
  The guest has no network permission and returns exact UTF-8 receipts and
  cursor updates for explicit host-managed resume and reset.

- `Client::exchange_stream` supports explicit direct trusted-network HTTP
  known-length POST followed by a streamed fixed-length or chunked report,
  with optional bounded Accept. The producer and consumer are independently
  verified on one private HTTP/1.1 connection with no credential or jar access,
  downgrade, proxy fallback, redirect, retry, replay or pooling.

- `Client::receive_stream` now supports explicit direct trusted-network HTTP
  GET with optional bounded Accept and fixed-length or chunked responses.
  It has no credential or cookie jar access, downgrade, proxy fallback,
  redirect, retry or pooling; an independent HTTP/1.1 peer verifies early
  report delivery at the exact 20 KiB cap.

- An independent verified HTTPS/1.1 and HTTP/2 manual SSE resume fixture
  demonstrates exact UTF-8 cursor bytes, no-update retention, an ID-only
  reset and one connection for each explicit call. The client README
  shows how to retain or clear the caller's saved cursor.

- Owned plaintext WebSocket sessions accept bracketed numeric IPv6 hosts
  with a separate port, including required subprotocol and stateless
  compression options. A single numeric dial preserves the bracketed Host
  header; verified WSS remains DNS-only.

- Verified HTTPS buffered-response streaming uploads now accept one explicit
  bounded origin Bearer on the existing routes, direct or through authenticated
  CONNECT. Plain forwarding and the explicit H2-only helper remain Accept-only;
  credentials are not retained, forwarded to the proxy or used for replay.

- The pure `http2` wire package now runs on Wasm-GC as well as linear Wasm and
  native. The HPACK interoperability check can compare a compiled Wasm-GC guest
  with system nghttp2. This does not add Wasm socket transports.

- Rate-limit direct and explicitly trusted forwarded clients by numeric IP
  with `rate_limit_client_ip`. Reconnecting does not change the key. Existing
  caller-key and identity policies, and raw peer metadata, are unchanged.

- The HTTPS example accepts a mounted default certificate and key via
  `SHANHAI_TLS_CERT` and `SHANHAI_TLS_KEY` for preflight, serving and reload;
  it still uses local demo fixtures when neither is set.

- Use the in-process LRU and cache-aside loaders on `wasm` as well as native;
  the Redis backend remains native-only.

- The generated minimal foreground runner accepts one canonical first-party
  middleware import in its runtime package, without staging whitebox tests or
  allowing other manifest changes. The direct binary, TestKit and owned HTTP
  reload exercise one shared app using plaintext security headers.

- The `shanhai.py new` Tasks and minimal starters accept an explicit bounded listener
  profile with `--config PATH` (Tasks also supports `--check-config --config PATH`).
  Native `Config::from_json_file` shares the existing closed schema; the
  starters continue to let valid environment overrides win.

- Configure the foreground `dev` port and listener limits in project-local
  `shanhai.dev.json`, with explicit CLI port precedence and no production changes.
  A saved limit change restarts the worker without recompiling unchanged sources;
  invalid saves preserve the running worker and in-session Tasks data/token.

- Add a Linux SQLite reservation example that rejects excess writes and keeps
  the HTTP loop responsive while an isolated transaction waits on a lock.
  Its keyed stock command commits a durable business receipt and provides
  a read-only HTTP lookup for unacknowledged reservations.

- Add `Client::subscribe_sse` for bounded same-URL reconnects after clean SSE
  responses, including heartbeats. It sends completed IDs, honors empty-ID
  reset, and stops at a 204 without retrying transport failures. Its new
  optional `max_reconnect_delay_ms` lets clean responses advertise a retry
  interval within caller-specified bounds; the default delay remains fixed.
  A verified HTTP/2 connection gracefully retired before its first request
  may be replaced once within the existing deadline and dial cap; it does not
  increment the response count. Already-sent requests are not replayed.

- Show how a Node-owned HTTP listener uses a compiled Wasm guest for Shanhai
  route matching and validation, with a repeatable curl interoperability check.

- Add a runnable linear-Wasm App example: a host-owned HTTP listener sends a
  binary note to a persistent guest and reads it back. Shanhai supplies the
  status, selected response headers, and body; the guest has no socket access.

- Add a separate instrumented provider-backed HTTP/3 root exchange with
  independent trusted aioquic receipt and normal driver drain.

- Measure a separate provider-backed streamed HTTP/3 form POST, verifying
  exact UTF-8 extraction and JSON receipt without Content-Length.

- Measure provider-backed grouped streaming responses, requiring both
  complete records, exact declared length and normal completion.

- Measure two sequential HTTP/3 preference requests on one verified
  connection, preserving separate Set-Cookie and split Cookie fields.

- Reproduce all four provider-backed HTTP/3 witnesses with a single
  committed-revision runner and independent, reconciled coverage reports.

- Include an owned WebSocket Ping, FIFO and fragmented-message live test
  in the native coverage harness with independent Python loopback proof.

- Instrument an owned WebSocket binary request and receipt followed by a
  peer-initiated normal Close with a Unicode reason and exact echo.

- Let owned WebSocket clients decline a delivered message with Close 1003
  (unsupported type), 1008 (application policy), or 1009 (too big for the
  application). Normal delivery and transport limits are unchanged.

- Instrument verified WSS with an isolated CA, exact synthetic bearer, ordered
  subprotocol offers, selected receipt and normal authenticated TLS shutdown.

- Exercise native SQLite code generation of ordinary and computed-column
  composite-key models with explicit projection and key ordering.

- Cover SQLite view code generation with exact nullable decoder source and
  no writable table factory.

- Allow application-owned atomic token costs on the in-process authenticated
  identity limiter while preserving one-token defaults.

- Stream rendered template pieces as escaped UTF-8 without buffering the
  complete rendered page.

- Allow an explicit verified WSS bearer on the existing multi-subprotocol
  option for protected rolling upgrades.

- Allow an owned WebSocket client to close with a bounded application code and
  UTF-8 reason, while preserving the default normal 1000 handshake.

- Let shared JSON object contracts explicitly declare nullable string
  properties while preserving required-field and string-rule semantics.

- Preserve one strong If-Match on direct negotiated verified HTTPS buffered PUT
  and PATCH, without retrying or replaying that conditional write. The same
  request can carry one bounded X-Request-Id for receipt correlation.

- Consume close-delimited verified HTTPS/1.1 SSE through a TLS close-notify,
  preserving event callbacks, byte limits, and explicit cursor resume.

- Optionally require an exact desired SQLite catalog before publishing a
  reviewed forward migration copy, with the target bound to the review.

- Preview a SQLite STRICT `NOT NULL` integer column with a literal Int64
  default, then rehearse it through the existing reviewed-copy workflow.

- Stream close-delimited verified HTTPS/1.1 GET responses only when their
  end is confirmed by an authenticated TLS close-notify.

- Stream a bounded POST and consume its incremental final report through an
  explicitly configured trusted HTTP forward proxy, without origin headers
  supplied by the caller or origin cookie jar access.

- Carry one explicit canonical traceparent on eligible direct negotiated
  HTTPS GET and HEAD requests.

- Expose bounded declared custom request trailers separately after buffered
  uploads on HTTP/1.1, HTTP/2 and HTTP/3.

- Negotiate HTTP/2 or HTTP/1.1 for direct verified HTTPS SSE consumption,
  preserving caller-confirmed cursor resume and optional per-call bearer auth.

- Stream a protected POST report over direct or CONNECT verified HTTPS with
  one explicit bounded origin Bearer, never indexed on HTTP/2.

- Preview one nullable SQLite STRICT column addition from two read-only
  snapshots, for explicit versioning and reviewed-copy rehearsal.

- Run the same bounded streaming POST and incremental report exchange through
  configured HTTPS CONNECT, with original-origin TLS verification and proxy-only
  Basic credentials on negotiated HTTP/1.1 and HTTP/2.

- Generate a runnable TestKit test for the unified minimal starter's real routes
  without adding runtime imports or opening a listener.

- Stream a bounded known-length POST and then consume its final response
  incrementally over one private direct verified HTTPS connection. For verified
  HTTP/1.1 direct or CONNECT exchanges, also complete close-delimited replies
  only at authenticated TLS close-notify, preserving bounded callback delivery.

- Opt in to managed HTTPS/HTTP3 certificate replacement with one published
  generation for new connections and retained contexts for existing peers.

- Stream headerless GET responses through an explicit trusted HTTP forward
  proxy, with opt-in scoped cookies applied only after complete framing.

- Preflight the managed HTTPS/HTTP3 pair without binding, reporting its
  loaded provider versions and actual HTTP/2 context configuration.

- Preview or exclusively export a parameterized GET handler registrar for the
  generated minimal starter, with explicit registration and foreground reload.

- Accept one explicit bounded bearer header for verified HTTPS response
  streaming, without retaining origin credentials or following redirects.

- Allow explicit bearer authentication on a verified WebSocket opening
  with a required subprotocol and optional stateless compression.

- Stream bounded verified HTTPS GET responses through sequential application
  callbacks over direct HTTP/1.1, HTTP/2, or configured CONNECT.

- Run TestKit request fixtures through the actual HostRouter without opening
  a socket, using the existing response capture and deadline.

- Serve a HostRouter over one managed HTTPS and HTTP/3 port with shared
  readiness, same-origin Alt-Svc, and coordinated shutdown.

- Run and reload the generated minimal HTTP starter with `dev --starter minimal`
  on loopback, without Tasks credentials or SQLite state.

- Validate one bounded JSON document from a streaming route using the same
  shared root rule, media policy and error envelope as buffered validation.

- Add a separate opt-in observer for confirmed local response writes over
  HTTP/1.x, HTTP/2 and HTTP/3 without changing legacy request observations.

- Support a bounded buffered POST and same-origin receipt GET through the
  configured trusted HTTP forward proxy, without automatic body replay.

- Accept explicit bearer authentication in bounded verified HTTPS SSE
  checkpoint batches; a confirmed stop sends no additional request.

- Document explicit Boolean query fields on canonical named GET operations
  without changing shared query-contract extraction. The catalog lookup also
  documents the `400 text/plain` returned for a repeated or invalid flag.

- Accept an explicit bounded bearer Authorization header on the default
  verified negotiated HTTPS client, including configured CONNECT.

- Stream required completion trailers over willing HTTP/1.1, HTTP/2 and
  capable HTTP/3 without changing the existing body sink interface.

- Carry one bounded request ID through default negotiated HTTPS and
  same-origin redirects, without forwarding it across origins.

- Document and audit explicitly named OPTIONS operations, including bodyless
  capability responses, without inferring router-generated OPTIONS.

- Serve HTTPS and HTTP/3 on one opt-in managed origin, including a shared
  OS-selected port and coordinated graceful shutdown.

- Allow one explicit bearer credential on a verified WebSocket opening,
  independently checked through a normal WSS catalog exchange and close.

- Validate bounded streamed URL-encoded forms against the same shared object
  contracts as buffered forms.

- Support the existing bounded OPTIONS, empty POST, PATCH and DELETE shapes
  on the default verified HTTPS CONNECT path.

- Let admitted bounded HTTP/3 streaming uploads without Content-Length wait
  for 100 Continue when the provider reports an open request.

- Apply the opt-in scoped cookie jar to default GET/HEAD through a configured
  HTTP forward proxy, including same-origin redirects and upload readback.

- Expose validated peer Close code and reason on owned WebSocket sessions,
  with independent normal WS and WSS verification.

- Let direct HTTPS/2 unknown-length uploads exclusively borrow an eligible
  idle session without displacing a nested request’s replacement session.

- Send HTTP/3 100 Continue for admitted, bounded known-length uploads when
  the loaded libquiche supports separate final HEADERS.

- Return an eligible fresh direct HTTPS/2 session to the idle pool after an
  unknown-length upload writes END_STREAM and completes the response.

- Combine a shared OpenAPI JSON response contract and disjoint explicit media
  schemas for the same named operation and status, without overwriting media.

- Let direct HTTPS/1.1 unknown-length uploads reuse an eligible idle
  connection without replaying the producer.

- Expose the serving HTTP protocol as typed request metadata without changing
  the existing HTTP/1 message-representation version.

- Generate SQLite composite-key models with read-only VIRTUAL and STORED
  columns, preserving typed writes to ordinary non-key columns.

- Accept an explicit bearer token for a single verified HTTPS SSE exchange,
  with exact same-URL resume verified against an independent Node peer.

- Apply a bounded nonsecret JSON listener profile to an existing Config and
  optionally override it from the environment, with a runnable native Hello example.

- Generate a minimal local-workspace HTTP service with `shanhai.py new --starter minimal`.

- Let an eligible completed direct HTTPS/1.1 unknown-length upload leave its
  clean connection in the idle pool for the next ordinary request.

- Stream unknown-length trusted-network HTTP uploads through the configured
  forward proxy with bounded chunked framing and no replay.

- Verify the bounded form_stream developer extractor over HTTP/3, with and
  without a declared content length.

- Drain already admitted HTTP/3 exchanges on normal shutdown under the server
  deadline; when supported, GOAWAY preserves previously opened lower streams.

- Opt into a private host-only Client cookie jar with scoped paths and
  monotonic Max-Age expiry; the default mutable cookie maps are unchanged.

- Stream unknown-length uploads over explicit direct trusted-network HTTP/1.1
  using bounded chunked request framing.

- Parse complete bounded URL-encoded forms from streamed request payloads,
  verified with an independent two-chunk HTTP/1.1 preview.

- Verify one-label HostRouter wildcard and exact precedence over authenticated
  HTTPS/1.1 and HTTPS/2 using an independent client.

- Stream unknown-length verified HTTPS uploads through configured authenticated
  CONNECT over negotiated H1 or H2, without replay.

- Add required single-field Request::form_typed with existing media checks
  and shared FromParam conversions.

- Add explicit one-label DNS wildcard HostRouter selection with exact-host
  precedence and independently verified HTTP/3 application routing.

- Add `Client::send_stream` for direct verified HTTPS uploads of unknown
  length, while retaining the existing required-length method signature.

- Add opt-in HTTP/3 exact-host application routing with independently verified
  buffered and streaming requests on two certificate-covered names.

- Let a fully completed cold direct HTTPS upload leave a clean HTTP/1.1 or
  HTTP/2 connection in the idle pool for the next ordinary request.

- Add source-checkout Wasm-GC support for the pure validation package. A
  separate consumer checks JSON input and its structured error envelope.
  This does not add a Wasm socket server.

- Enable the HTTP wire codecs and router on Wasm-GC without enabling native
  sockets or entropy-dependent utilities. A standalone caller parses a complete
  HTTP/1.1 head; the Node host example also runs the Wasm-GC order-route guest.

- Verify a separate offline consumer on the supported Wasm target, importing
  the published HTTP, router and validation module paths.

- Add a required single-field Request::query_typed extractor that reuses
  FromParam conversions without changing repeated or optional accessors.

- Reuse clean direct HTTPS/1.1 idle upload leases on Linux, and use a fresh
  connection before streaming if an ordinary idle close is already queued.

- Verify a complete HTTP/3 multipart title is read before the client sends
  its attachment, with exact file metadata and bytes in the receipt.

- Demonstrate one durable SQLite registration receipt for a repeated business
  POST, verified independently over HTTP before and after restart.

- HTTP/3 streaming routes support uploads without Content-Length; reads remain
  route-bounded and complete only after the stream's Finished event.

- Stream known-length cleartext HTTP uploads through the configured forward
  proxy without direct fallback or producer replay.

- Read bounded S3 ListObjectsV2 pages with explicit continuation tokens while
  retaining first-page behavior on the generic Storage trait.

- Stream known-length uploads over explicit direct cleartext HTTP/1.1,
  without proxying, retry, or automatic replay.

- Stream known-length PUT and PATCH through `Client::send_upload` without
  replay, retaining the POST-only scope of `Client::send_h2_upload`.

- Allow an explicit zero-length HTTPS streaming POST without invoking its
  producer.

- Verify the actual offline Moon registry ZIP, including its required
  metadata, README assets, native adapters and checkout-only exclusions.

- Reuse an exclusively checked-out idle HTTP/2 session for direct
  streaming uploads without blocking same-client producer requests.

- Demonstrate SQLite revision-checked note edits with typed HTTP commands,
  matching strong validators, and independent SQLite readback.

- Stream known-length HTTPS uploads through the configured CONNECT proxy
  over negotiated HTTP/1.1 or HTTP/2 without producer replay.

- Add `Client::send_upload` for direct verified, known-length HTTPS POSTs,
  choosing HTTP/1.1 or HTTP/2 before starting the producer without replay.

- Verify the README local sibling-workspace dependency recipe with a real
  offline native consumer.

- Document and rehearse the 0.4 module namespace migration of an existing
  generated Tasks application, preserving its edits and persisted row.

- Demonstrate a bookmarkable HTTP/3 comparison receipt: one form POST,
  bodyless 303 redirect, and repeated ordered read-only GETs.

### Changed

- Direct developers to register generated minimal GET handlers on the app
  shared by HTTP and TestKit.

- The HTTP/3 UDP loop owns native response writes. A response sink serializes
  grouped writes. A later, opt-in streaming route can consume admitted
  known-length HTTP/3 uploads before FIN and return a complete early receipt
  when it no longer needs the rest of the upload. Buffered routes are unchanged.

## 0.4.0 — 2026-12-23

### Added

- Published to mooncakes.io as `lztxwd6666/shanhai-web` at `0.4.0` (the
  registry currently rejects major versions above 0); consumers can depend on
  the registry module while source tags and checkouts remain available.

- Native loopback shutdown rehearsal verifies SIGTERM closes an idle HTTP/1.1
  connection while an accepted request finishes before the process exits.

- Verify HTTP/3 discovery from a verified HTTPS/2 origin using curl and a
  temporary Alt-Svc cache.

- Export read-only typed row decoders for SQLite views with supported
  catalog types, without inferring keys or writes.

- The OTLP report example now verifies explicit client-child span propagation
  to an independent HTTP peer and correlation with the exported server span.

- Add a localized catalog suggestion form example with invariant validation
  fields, English/French feedback, and an independently checked receipt.

- Explicit histogram observations can retain their latest sampled trace and
  exact measured value for OTLP correlation without changing Prometheus.

- Validate SQLite SET fields before a typed update with grouped eligibility.

- Validate decoded request queries with shared object contracts, preserving
  repeated string arrays and the standard validation response envelope.

- Explicit sampled counter increments can carry one bounded OTLP exemplar
  per series, linking the measurement to the active trace and span.

- Independent verification of an explicit server WebSocket close after the
  final application receipt, including the peer’s normal close reply.

- Verify a SQLite application view and audit trigger across a reviewed
  copy rename, reversal, and forward replay.

- Rehearse restoring a closed Tasks SQLite backup into separate launcher state,
  with exact persisted readback and proof that new writes leave the original
  database unchanged.

- WebSocket handlers can opt into server-preferred application subprotocol
  selection, verified by an independent client exchange and normal close.

- Declare checked local OpenAPI response links between named operations; the
  live catalog follows its DELETE response link to the refreshed collection.

- Verify the generated Tasks release through its file-credential launcher:
  configuration preflight, SQLite persistence, and authenticated restart
  on owned loopback without installing a systemd service.

- Share repeated string query filters between OpenAPI form/explode parameter
  schemas and application validation; the live catalog verifies selection.

- Dynamic buffered GET and HEAD responses can explicitly opt into Last-Modified
  revalidation with unchanged If-None-Match precedence and retained metadata.

- Independent loopback proof that localized identity and gzip responses retain
  both cache variation dimensions and exact selected-language bytes.

- Independent HTTP/1.1 multipart check that waits for an actual 100 Continue
  before sending attachment bytes and verifies the final receipt.

- Define reusable OpenAPI schema components explicitly in the canonical
  named-route document, with a live referenced catalog import contract.

- SQLite connections accept explicit transaction decisions inside a
  savepoint, so an application can decline optional work without raising.

- The middleware catalog example revalidates the selected identity or gzip
  representation, retaining its validator and Vary on conditional GET and HEAD 304s.

- Independent IMF-fixdate reference vectors for both directions across Unix
  epoch and Gregorian month and century boundaries.

- Let the canonical named-route OpenAPI builder explicitly document bodyless
  POST, PUT and PATCH commands without weakening missing-body checks.

- The owned WebSocket client can offer multiple bounded subprotocols on one
  verified TLS connection and returns the selected token.

- Conditional bound aggregate counts preserve the input for other measures;
  a disposable SQLite jobs report independently verifies totals and empty input.

- Independent loopback check for serving embedded HTML, CSS and binary assets
  from a native executable deployed without its asset directory.

- Compose two matching projections with bound UNION ALL, branch-local
  paging and optional outer order, verified with an independent SQLite report.

- Bound filters on aliased LEFT JOINs preserve groups with no matching
  child rows, verified by an independent SQLite report.

- Reproducible paced HTTP/3 loopback latency observation with one verified
  connection, serial GETs, completed responses, and build provenance.

- A runnable SQLite inventory request unit-of-work example verifies explicit
  commit/rollback decisions, pool loan counts and independent SQLite readback.

- The live OpenAPI catalog demonstrates a bounded multipart upload with
  shared text metadata validation and exact binary download readback.

- Validate URL-encoded forms with a shared object contract, retaining
  repeated string fields in order and documenting the same schema in OpenAPI.

- Default Client supports a bounded nonempty buffered PUT through its configured
  authenticated HTTPS CONNECT proxy, with verified H2 and H1 readback.

- Buffered handlers can explicitly revalidate a selected GET/HEAD response
  with its own ETag. The live catalog preview shows bodyless matching 304s
  while retaining ETag and Vary.

- SQLite CLI schema generation supports a bounded two-integer composite key
  on STRICT WITHOUT ROWID tables with typed CRUD, preserving single-key APIs.

- Native bounded OTLP access-log batches correlate registered-route dispatch
  with local server spans, without exporting concrete URLs or request data.

- The canonical named-route OpenAPI aggregate accepts explicit response
  headers by operation and status, while preserving both earlier builders.

- Unified root JSON rule extraction supports array, scalar and object
  contracts with the existing object API and central error handling.

- A native disk CSV example independently verifies multipart byte ranges and
  a complete streamed file on a reused HTTP/1.1 connection.

- Packaged Tasks can check an explicitly selected existing database read-only
  with the readiness projection, without credentials, migration or binding.

- A live catalog comparison form demonstrates bounded URL-encoded extraction
  of repeated fields, preserving the selected card order and escaping.

- Foreground Tasks compiler diagnostics identify the original captured
  source file and line across working directories and private builds.

- A disposable Tasks STRICT-copy rehearsal preserves the v1 migration,
  exports a typed model, and verifies HTTP read/write and ID continuity.

- The server-rendered catalog example includes a real GET search form with
  escaped query redisplay, filtered cards and an explicit empty state.

- An independent loopback observability example correlates a real catalog
  request’s JSON access log with its OTLP server span and route counter.

- Foreground Tasks development can watch a fixed app-owned domain package;
  a live domain-only save changes new tasks without losing existing state.

- A runnable private report walkthrough verifies grouped bearer, role and
  identity-keyed quota composition across two report views and refill.

- The HTTPS example offers a non-binding configuration preflight that
  initializes enabled TLS settings before reporting sanitized capabilities.

- Generated Tasks lists support optional ID-based continuation without
  offset shifts when earlier tasks leave the selected completion filter.

- Generated Tasks foreground dev admits canonical SSE and template imports
  together, retaining the fixed build and source staging rules.

- The generated Tasks starter supports a single-field completion PATCH,
  preserving the existing title and leaving full PUT unchanged.

- An opt-in named OpenAPI route coverage audit compares actual registrations
  and documented operations, accounting for explicit exclusions and aliases.

- The SSE batch coordinator optionally confirms an explicit empty-ID reset
  with the caller, clears the cursor and stops without an automatic restart.

- A media-aware named OpenAPI document builder supports explicit request and
  response content, including top-level JSON arrays and text receipts; the
  legacy builder is unchanged.

- Named-route OpenAPI can share explicit query contracts on write operations
  as well as GET, demonstrated by the catalog's non-persisting PATCH preview.

- Owned WebSocket subprotocol sessions can also explicitly require stateless
  compression, verified over WS and WSS without changing the default.

- Named-route OpenAPI aggregation can reuse explicit header contracts for
  string constraints with case-insensitive parameter-name checks.

- Named-route OpenAPI aggregation can reuse explicit decoded query contracts
  for string length and enum constraints, as verified with the live catalog.

- Experimental owned WebSocket sessions can require one exact application
  subprotocol; independent WS and verified WSS peers confirm selection,
  application exchange and normal close.

- Experimental owned WebSocket sessions can send a Ping under one deadline,
  preserve pending application messages and resume fragmented receive after Pong.

- `Client::consume_sse_batches` coordinates finite SSE responses with a total
  deadline, response cap and explicit checkpoint confirmation, without
  inventing a cursor or automatically retrying an incomplete response.

- An independent Node h2c SSE replay check verifies the observed cursor,
  clean stream completion and subsequent request on one HTTP/2 session.

- Generated Tasks foreground dev accepts the canonical first-party template
  import while keeping the rest of the starter package configuration fixed;
  a disposable live app renders escaped HTML after reload.

- The generated SQLite model fixture demonstrates explicit one-query typed
  relation loading, preserving unmatched parents and ordering related notes.

- Experimental owned WebSocket sessions can explicitly require stateless
  permessage-deflate; independent WS/WSS peers confirm actual compressed
  frames in both directions and fragmented messages with control frames.

- Owned WebSocket sends now fragment text and binary messages up to 4 MiB
  under one deadline; independent ws/wss peers verify exact reassembly of
  ordinary document and attachment messages.

- Copy-only reviewed SQLite migrations can reverse one latest verified
  ordinary single-column CREATE INDEX via a structured DROP INDEX and
  forward replay; arbitrary down SQL remains unsupported.

- `Client::consume_sse` adds direct verified HTTPS/1.1 to the existing
  bounded SSE response and caller-owned cursor workflow; the frozen plain
  `consume_sse_once` entry is unchanged.

- The owned native WebSocket session also connects to verified WSS using
  a direct outbound standard TLS adapter, with a local custom-CA proof of
  SNI, HTTP/1 upgrade, messages and normal close in both directions.

- Experimental native `ws.ClientSession` owns a direct trusted plaintext
  connection, bounded text/binary exchange, incoming fragmentation, Ping/Pong
  and normal close; existing caller-owned helpers retain their contracts.

- The authenticated HTTP/3 smoke checks POST-only route discovery (empty
  OPTIONS 204 and GET 405 with the same exact Allow) before a successful echo.

- `JsonObjectContract::closed` shares unknown-property rejection and
  `additionalProperties: false` schema rendering, retaining the open default.
  The live catalog confirms a misspelled write field returns 422 without mutation.

- Default multiplexed HTTPS requests with a valid bounded jar Cookie can
  reuse their HTTP/2 session; independent light/dark preference workflow
  verifies per-request jar updates without widening streaming upload scope.

- Default direct negotiated HTTPS accepts bounded buffered PATCH and
  bodyless DELETE, verified through a real Node catalog update/read/delete
  workflow on HTTP/2 and HTTP/1.1 without widening proxy or one-shot scope.

- An opt-in matched HTTPS loopback probe records serial HTTP/1.1 and HTTP/2
  request completion times in eight alternating pairs on one server process.

- The storage example includes a bounded metadata-only multipart preview
  with independent HTTP verification of a quoted semicolon filename.

- Default direct negotiated HTTPS accepts bounded nonempty PUT uploads;
  the independent Node peer verifies receipt and exact readback on h2 and h1
  without widening proxy or explicit one-shot admission.

- The one-shot SSE client supports finite Content-Length batches as well as
  chunked streams; an independent loopback peer verifies cursor inheritance,
  exact completion and client closure before peer EOF.

- The live OpenAPI catalog documents the collection refresh after DELETE
  with a standard response link and verifies the linked GET over HTTP.

- The generated Tasks live smoke verifies that filtering precedes pagination
  across pending and completed tasks in a disposable SQLite database.

- SQLite model generation names unsupported table or column identifiers in
  the CLI diagnostic without rewriting names or emitting partial source.

- Default negotiated HTTPS HEAD accepts a single canonical If-Modified-Since
  date, so callers can check for a changed representation without fetching its
  body over verified HTTP/2 or negotiated HTTP/1.1.

- The default authenticated HTTP/3 smoke checks embedded asset downloads,
  byte ranges and 304 revalidation, with matching server outcomes.

- The live OpenAPI example returns a content ETag and supports conditional
  retrieval of its generated document without resending unchanged bytes.

- The HTTPS close-notify check now verifies the response and orderly TLS EOF
  with hostname-verified mutual TLS over HTTP/1.1 on TLS 1.2 and TLS 1.3.

- Forward SQLite migration copies must pass SQLite quick_check before
  publication, in addition to the existing foreign-key and ledger checks.

- The one-shot SSE client example accepts a cursor for a second invocation
  against the same URL; independent loopback verification checks the exact
  Last-Event-ID header and the resumed event.

- Default negotiated HTTPS GET accepts a single canonical If-Modified-Since
  date for origins that use Last-Modified rather than ETags; independently
  verified over HTTP/2 and negotiated HTTP/1.1.

- SQLite model generation projects supported VIRTUAL generated columns as
  read-only fields, including after a reviewed copy-only schema migration.

- The live OpenAPI catalog serves its generated document at `/openapi.json`;
  the loopback verifier checks byte parity with command output and can validate
  the HTTP response with the pinned OpenAPI validator.

- An HTTP/3-only curl check verifies static asset HEAD metadata over
  authenticated QUIC independently of the aioquic smoke.

- The HTTP/3 demo serves an embedded static asset and verifies range
  responses, and ETag revalidation with an authenticated client.

- SQLite model generation includes supported STORED generated columns as
  typed read-only fields.

- Shared typed table schemas can declare a writable subset without dropping
  read-only columns from the result projection.

- The catalog demo links to a named numeric detail route and verifies that
  its literal new-item page remains distinct.

- The default negotiated HTTPS client accepts one quoted entity tag on a
  conditional HEAD over HTTP/2 or HTTP/1.1.

- Forward SQLite migration copy reviews list the checksum of each pending
  SQL file without changing the overall approval digest.

- The middleware demo exposes completed-response wire metrics separately
  from dispatch metrics and verifies both with an independent scrape.

- The one-shot SSE example verifies exact UTF-8 cursor resume when the
  leading BOM, an ID character and CRLF span HTTP chunks.

- The generated SQLite WITHOUT ROWID example verifies no-op and selective
  upserts, with independent readback of the unchanged blob.

- The live OpenAPI catalog verifies that two successful POSTs return distinct
  locations and that each location reads back its own record.

- A Node.js loopback check verifies that the default HTTPS client reuses an
  authenticated HTTP/1.1 connection when the peer selects no ALPN.

- The authenticated HTTP/3 smoke verifies SSE replay and the empty 204 for
  an up-to-date cursor, then checks that the same connection still serves GETs.

### Fixed

- Accept an explicitly empty Content-Length: 0 response on the default
  multiplexed HTTP/2 client, including a bodyless 303 receipt redirect.

- Detect when an earlier unguarded word route shadows a later decimal route
  at startup; route matching order is unchanged.

- Newly gzip-encoded 200 responses no longer advertise byte ranges for
  the identity representation. Identity and pre-encoded responses are unchanged.

- Keep the SQLite migration ledger in the main database when a TEMP table
  has the same name.

- An HTTP/2 session still starting at client pool close can finish its own
  request without joining the reopened pool.

- The catalog comparison form redirects to a repeatable GET result so a
  browser refresh does not resubmit the POST.

- Finishing an in-flight plain or negotiated HTTPS HTTP/1.1 request after
  `Client::close()` no longer repopulates the idle pool.

- `JsonFieldRule::Integer` now enforces and documents integer values even
  when the supplied number rule omits `integer=true`. Use `Number` when
  fractional values are intended.

- Generated Tasks liveness and readiness responses explicitly tell HTTP caches
  not to store probe results.

- Remove a stored host cookie on explicit `Max-Age=0` rather than resending
  its empty replacement value.

- Stop bounded SSE batches cleanly on a bodyless HTTP/1.1 204, retaining the
  confirmed cursor without reconnecting.

- Bound collector acknowledgment bodies for OTLP metrics and trace report
  APIs. Oversized HTTP-success acknowledgments report unknown acceptance; no
  retry is sent. Legacy status-only exporters are unchanged.

- A bare nested array validation kind emits the required unconstrained
  OpenAPI array items schema, verified through actual catalog creation/readback.

- Foreground Tasks development retains its disposable database and token
  after a ready worker exits, waiting for a new stable edit without auto-respawn.

- The live OpenAPI catalog applies validated PATCH state, priority and tags
  rather than silently dropping them; partial writes preserve omitted fields.

- Multipart Content-Disposition parameter splitting preserves semicolons
  inside quoted field names and display filenames.

- Tasks `dev` accepts workspace formatting with both generated members intact.

- The coverage regression gate now evaluates the full coverage report
  (`coverage-full.txt`), so a file reaching complete coverage is no longer
  omitted from its package roll-up and cannot artificially lower the package
  percentage.

## 1.3.0 — 2026-12-21

### Added

- Default negotiated HTTPS supports bodyless, headerless OPTIONS for a
  direct resource request over HTTP/2 or HTTP/1.1.

- The generated SQLite WITHOUT ROWID example verifies a returning delete
  and independently confirms that decoder rejection leaves the row intact.

- The middleware demo checks an ordinary CORS preflight and catalog GET,
  plus the Origin-free response, with an independent HTTP client.

- The HTTP/3 smoke requires server certificate and localhost name verification
  against its own temporary certificate authority.

- The live OpenAPI catalog keeps state, priority, and tags in item and
  collection reads and checks all three against the shared write rules.

- The middleware example verifies identity and gzip framing and validators
  against an independent HTTP/1.1 client.

- Default negotiated HTTPS carries one bounded `Accept-Language` preference
  on a bodyless GET over HTTP/2 or negotiated HTTP/1.1.

- The WebSocket example interop check now verifies exact text and binary
  echoes on the same connection, with and without negotiated compression.

- The vhost TLS smoke now has a Node interop mode that verifies HTTP/2
  selection even when a trusted client offers HTTP/1.1 first.

- The SQLite rename rehearsal verifies that typed model drift disappears on
  reversal and returns byte-for-byte on forward replay.

- The OpenAPI catalog fixture checks both emitted Path Items against live
  HTTP OPTIONS Allow headers, including the router's automatic methods.

- The embedded resource demo includes an independent HTTP/1.1 check for
  matching and nonmatching strong `If-Range` validators.

- `shanhai.py generate --diff FILE` shows a read-only unified diff for a
  changed SQLite model and uses the same drift exit code as `--check`.

- Default negotiated HTTPS accepts one bounded `If-None-Match` entity tag
  on a bodyless GET, over HTTP/2 or the negotiated HTTP/1.1 fallback.
- Default negotiated HTTPS forwards a single bounded closed or open-ended
  byte range on a bodyless GET, without adding conditional resume support.
- Route-level middleware: every `App` and `RouteGroup` registration accepts
  `layers=` with the fixed order app → outer group → inner group → route →
  handler; `@middleware.timeout(ms, status=504)` adds a cooperative handler
  deadline that returns `None` for invalid configuration.
- Per-route JSON decoding limits: `json_limit=` (default 2 MiB, bounded by
  `body_limit=`) is shared by `Request::json`, number-repr extraction, and typed
  `Json[T]` extraction.
- Application-level error responses: `App::on_error((req, err) => Response?)`
  takes precedence over the built-in mapping and global
  `register_error_mapper` fallback, stays isolated across `HostRouter` apps,
  and falls back to a safe 500 (with log-only detail) when the formatter raises.
- Request-outcome observation: `server.Config::request_observer` reports one
  bounded `RequestOutcome` per completed response across HTTP/1.x, HTTP/2, and
  HTTP/3, including early 400/408/413/417/431 responses and streaming
  completion; `middleware.logger_observer` and
  `observe.request_metrics(registry)` provide log and Prometheus adapters.
- Trusted-proxy client resolution: `@middleware.trusted_proxy` parses RFC 7239
  `Forwarded` or `X-Forwarded-For` only from explicit trusted IPv4/IPv6
  addresses/CIDRs, with opt-in `client_proto()`/`client_host()` and
  `Request::client_addr()` falling back to `peer_addr()`.
- Design note [docs/PRECISE-TYPES-DESIGN.md](docs/PRECISE-TYPES-DESIGN.md)
  records the compatibility decision for exact Decimal/date-time/bool/JSON
  types; implementation is deferred.
- Shared `JsonFieldRule` validation constraints (string enum/length, integer
  and number minimum/maximum, array `minItems`/`maxItems`/item rules, nested
  object/array contracts) drive both `JsonObjectContract` validation and
  OpenAPI JSON Schema; `Request::validate_json(contract,
  require_content_type~=false)` maps contract failures to the versioned `422`
  envelope while `400`/`413`/`415` remain distinct. The OpenAPI fixture
  exercises enum, integer range, and array constraints against the pinned
  validator and live loopback checks.
- Design notes [docs/COMPOSITE-KEYS-DESIGN.md](docs/COMPOSITE-KEYS-DESIGN.md)
  and [docs/POSTGRES-STREAMING-DESIGN.md](docs/POSTGRES-STREAMING-DESIGN.md)
  record the compatibility decisions and acceptance bars for composite primary
  keys and PostgreSQL COPY/large-result streaming; implementation is deferred.
- Security defaults and negative-regression matrix
  [docs/SECURITY-MATRIX.md](docs/SECURITY-MATRIX.md) records shipped defaults,
  test locations, and residual operational boundaries.

### Security

- `bearer`, `bearer_async`, and `jwt_hs256` now require exactly one
  `Authorization` header and reject duplicate singleton headers, matching
  `basic_auth`; the hardened paths have negative regression tests.
- `extract[T]` no longer copies arbitrary non-HTTP error text into a `400`
  response: a custom extractor's unexpected failure becomes the safe `500
  internal server error` with detail kept only in `ERROR_DETAIL_KEY`.
- scrypt now bounds `N`, `N*r` memory blocks, and `N*r*p` work units before
  allocating, so crafted stored PHC parameters cannot trigger unbounded
  OOM/CPU work; negative session `max_age` fails closed and cookies minted
  without expiry are rejected once `max_age` is enabled.

### Removed

- The CI roadmap snapshot gate and `scripts/ci/roadmap_snapshot.py` were
  removed; `docs/ROADMAP.md` no longer tracks codebase line, symbol, or test
  counts. `scripts/ci/release_check.py` remains in CI.
- The stale manual `client/interop/h2_sequential_smoke.py` fixture and its
  `http2_sequential_wbtest.mbt`/peer script were removed; their pool
  expectations predated default HTTP/2 multiplexing, and the active coverage
  path is `scripts/load/client_default_loopback.py`.

### Fixed

- SQLite copy-only rename rehearsal refuses forward files that contain
  anything other than the matching single column rename.

- Default HTTPS requests use the already negotiated HTTP/1.1 connection
  when the origin selects it during HTTP/2 negotiation. Persistent responses
  let later requests reuse the connection without another handshake.

- `shanhai.py dev` uses the generated module name from `moon.mod`, so
  renaming the project directory within the same parent no longer breaks startup.

- SQLite model generation outputs Moon-formatted source so a normal
  `moon fmt` does not make `generate --check` report false drift.

- `shanhai.py dev` retries once from a stable save if the first successful build
  was already outdated before startup, rather than exiting immediately.

- SQLite model generation refuses schemas whose generated read projection
  cannot prepare, rather than exporting a model that fails when first read.

## 1.2.0 — 2026-12-19

### Changed — client coverage raised to 81.5% and added to the absolute gate

Deterministic tests now cover the one-shot HTTP/2 driver's error and
flow-control branches (invalid options and targets, EOF/read-size failures,
malformed and oversized frames, peer SETTINGS validation, mid-stream SETTINGS
and PING handling, GOAWAY decode errors, WINDOW_UPDATE validation and window
overflow, padded-DATA receive-window bounds, credit replenishment, optional
request fields, sequential stream reuse, and decoded body limits) and the
default client's redirect and verb boundaries (302 POST-to-GET rewrite,
non-http redirect rejection, redirect hop cap, dot-segment collapse, and
ordinary/extension verbs). Local instrumented coverage reports `client`
2081/2554 points of the full summary (81.48%; 81.05% in the regression
summary), up from 78.45% on the `81c1c4b` baseline. `client` is added to
`scripts/ci/coverage-absolute.txt` with an 80% floor and 2554-point
denominator, and `scripts/ci/coverage-baseline.txt` records 81.0.

### Changed — test time-dependency audit and deterministic synchronization

`docs/TESTING.md` now records the rules for time and scheduling in tests and
inventories the 2026-12-19 audit of every `*_test.mbt`/`*_wbtest.mbt`
`Date`/`now`/`now_millis`/`@async.sleep` use. Fixed-sleep ordering guesses were
replaced with deterministic synchronization: the lock-write cancellation test
waits for the writer to enter the transport, the accept/shutdown tests gate
the draining handler on a semaphore and poll for listener closure, the HTTP/2
multiplex loopback peer sends GOAWAY before the response bytes, and cancelled
upload cleanup polls peer statistics instead of sleeping. The Redis fixed
window, HTTPS/2 redirect deadline, drain watchdog, and handshake-failure
tests use documented margins or immediate failure paths; the TLS handshake
failure test no longer spends five seconds waiting out its own deadline.

### Changed — 1.x scope boundaries closed for the WebSocket client, routing, TLS providers, and migrations

The `ws` client surface is frozen for 1.x as caller-owned lower-level
primitives (`generate_client_key`, `build_client_opening`,
`validate_client_handshake`, `exchange_client_opening`, `decode_client_text`,
`encode_client_text`); a reusable session, TLS client integration,
reconnection/cancellation, fragmentation assembly, and permessage-deflate
negotiation are not promised in 1.x. `ws/client_boundary_test.mbt` now locks
explicit rejection of server-negotiated extensions, malformed upgrade fields,
bad authorities/targets, invalid UTF-8, masked server frames, oversized
payloads, one-shot opening exchange failures (invalid deadline, EOF, empty
reads, invalid build input), and no-retry behavior. `docs/ROADMAP.md` and
`docs/COMPATIBILITY.md` also record arbitrary regex path constraints, HTTP/3
listener routing, wildcard hosts, open-ended TLS provider certification
beyond the verified Ubuntu 22.04/24.04 Linux OpenSSL 3.x runners, in-place CLI
migration apply, general down migrations, and zero-downtime dev runners as
explicit 1.x non-goals instead of open items.

### Fixed — early HTTP/2 upload responses

A verified HTTP/2 upload now returns the complete early final response
without waiting for a suspended cooperative producer. After reading it, the
client closes the unfinished upload stream without closing the connection.
Independent Node.js tests cover both a standalone upload and a concurrent GET.

### Added — release dry-run, roadmap snapshot checks, and 1.x scope decisions

`scripts/ci/release_check.py` runs a local, non-publishing release dry-run
(version agreement, required files and RELEASING sections, non-empty changelog
section, source manifest forbidden-artifact scan, and a source-archive build in
a cleaned temporary directory). `scripts/ci/roadmap_snapshot.py` deterministically
checks or refreshes the `docs/ROADMAP.md` status snapshot (packages, non-test
lines, test files, `pub` symbols; the native test count is supplied from a
measured `moon test --target native` run). Both have unit tests and run in the
CI `check` job. Documentation now records the unified three-backend request
transaction handler behavior matrix with test links, the 1.x decision that
JWKS/RS256/OIDC/OAuth2 remain outside built-in core authentication (HS256-only
`jwt_hs256` plus verifier callbacks/gateways), and the explicit MySQL/CLI
supported-and-unsupported boundaries; the pending-task list is replaced by
`PENDING-ITERATION-TASKS-2026-12-19.md`.

### Added — performance regression gate and parser robustness coverage

CI `benchmark (release)` now runs `scripts/ci/perf_gate.py` and its unit tests:
the gate repeats `scripts/bench_harness` three times, takes per-case minima,
and enforces structural ratio bounds (codec/router relationships, O(1)
`App::resolve` plateau, linear legacy scan growth) instead of a single absolute
latency, failing nonzero on malformed, unresolved, missing, or regressed
samples. Deterministic OpenAPI metadata/schema fuzz tests cover header/query
parameter names, response descriptions, document titles/versions, and JSON
object schema rendering on native and wasm; client multiplex
malformed-frame/state-machine tests cover bad SETTINGS/PING/WINDOW_UPDATE,
GOAWAY/RST_STREAM boundaries, CONTINUATION and header-block limits, response
fields/trailers, DATA ordering, and pool removal.

### Added — MySQL filter helpers, codegen compile loop, and CLI scope

`@mysql.Table[T]` now provides `list_filter`, `count_filter`, `update_filter`,
and `delete_filter` over the shared `@db.Filter` grouped expressions, with live
MariaDB tests for nested AND/OR/NOT, `NULL`/`IN`, paging, changed-row update
counts, and empty/invalid/over-complex group guards that leave the connection
usable. `scripts/load/db_codegen_loopback.py` (with
`examples/db_codegen_probe`) renders live PostgreSQL/MySQL schema codegen
output, verifies `moon check --target native --deny-warn` and a byte-stable
`moon fmt` result, and cleans up disposable tables; the live codegen tests now
also reject generated columns and views. MySQL `update_get`, `delete_get`,
`insert_get_atomic`, and the migration execution runner are explicitly
documented as unsupported in 1.x rather than implicit gaps. `shanhai.py
generate`/`migrate` are explicitly SQLite-snapshot-only CLIs; unsupported
`--postgres`/`--mysql` backend flags and invalid option combinations are
rejected by argparse before any file is opened, with tests and a docs contract
gate locking the boundary.

### Changed — coverage job runs live Redis/MariaDB and single-pass reports

The CI coverage job now provisions disposable Redis 7 and MariaDB 10.11
services alongside PostgreSQL 16, installs MariaDB Connector/C, creates a
dedicated `SHANHAI_MYSQL_HANDLER_TEST_DATABASE`, and exports the MySQL and
Redis variables so live fixed-window rate-limiter, MySQL transaction-handler,
and typed-table tests run in the measured pass. `client_default_loopback.py
--coverage` now builds its summary and full report from the single `moon test
--enable-coverage` trace instead of re-running the suite through `moon coverage
analyze`, which had silently executed stateful loopback fixtures twice. Live
Redis tests cover TTL, key/identity isolation, and real error replies under
both failure policies; the MySQL handler fixture recreates its table for
repeatable runs; and new deterministic client loopback tests cover SSE,
forward-proxy, mux, and redirect guard branches. Measured baselines rise to
`client` 75.2, `integrations` 83.8, and `db/mysql` 80.8.

### Added — default Client HTTP/2 multiplexing, streaming upload, and proxy auth

Eligible direct verified requests on default `Client::send` now share one
concurrent HTTP/2 connection per origin/trust with peer concurrency/window/frame
limits, flow-control credit, PING, GOAWAY drain, RST_STREAM, trailers,
cancellation reset, idle probing, and pool cleanup. Adds bounded-memory
`Client::send_h2_upload` streaming with flow-control backpressure and optional
verified content length, plus `Client::proxy_auth` Basic credentials for
CONNECT and plain HTTP forwarding with 407 diagnostics and no origin/log
leakage. Formalizes SSE `consume_sse_once` as a direct plain HTTP/1.1 one-shot
boundary and WebSocket client helpers as lower-level primitives, with locked
regression tests and an independent Node.js HTTP/2/proxy CI driver.

### Added — MySQL typed tables, typed bindings, binary decoding, and codegen parity

`db/mysql` now provides synchronous `Table[T]` CRUD (`find`/`list`/`list_where`/
`count`/`count_where`/`insert`/`insert_get`/`insert_validated`/`insert_many`/
`insert_many_strict`/`update`/`update_where`/`update_many`/`upsert`/`delete`/
`delete_where`/`exists_where`), shared `TableSchema` construction, typed value
binding (`interpolate_values`, `execute_values`, `query_bytes_values`), and
explicit binary result decoding (`ColumnType`, `decode_cell`, `query_rows_typed`).
Adds live-connection schema codegen (`render_table_source`) using the shared
`schema_codegen` renderer plus read-only `migration_status` and
`migration_forward_preview` for MySQL; PostgreSQL exposure is documented and
tested alongside the existing migration preview. Includes the runnable
`examples/mysql_table` typed CRUD/transaction example and the cross-backend
capability matrix in `docs/DATABASE.md`.

### Added — explicit OpenAPI header parameters and standard validator gate

Named-route and mixed OpenAPI document builders accept optional string
header parameters per operation (`header_fields`), rejecting reserved,
duplicate, invalid, and non-string declarations. CI now validates the
checked-in OpenAPI fixtures with pinned `openapi-spec-validator==0.7.1`
and byte-compares regenerated documents.

### Added — live TLS certificate reload and supported Linux TLS status

`server/tls.Context::reload` validates a replacement certificate/key pair,
ALPN, mTLS policy, and SNI hosts in a fresh context before atomically
swapping the active handle; failures keep the old certificate serving and
old contexts stay alive until `close`. The HTTPS example supports
`SHANHAI_TLS_RELOAD_MS`, `tls_verified_loopback.py --live-reload` verifies
replacement/failure/recovery without restart, including an established keep-alive
connection, concurrent handshakes, and SNI host certificate replay; the TLS
provider CI matrix runs on Ubuntu 22.04 and 24.04. Linux OpenSSL 3.x TLS is promoted
from experimental to medium.

### Added — SQLite reverse-rename rehearsal on a new copy

The migration CLI can rehearse one caller-declared column rename and
remove the latest verified migration from a new SQLite copy's ledger.
Review and approval bind the rename and destination. The source stays
untouched, and arbitrary down SQL and in-place rollback remain unsupported.

### Added — one-shot native SSE client

`Client::consume_sse_once` delivers SSE events from a trusted, direct plain
HTTP/1.1 chunked response before the peer finishes. It closes on stop and
returns cursor updates only after complete framing. It does not reconnect,
follow redirects, or use a proxy or HTTPS.

### Added — TLS provider verification matrix and stricter fixtures

`scripts/load/tls_verified_loopback.py` now generates CA/server/client
fixtures with explicit keyUsage for strict OpenSSL builds, and a
`tls-provider-matrix` CI job runs the full TLS 1.2/1.3, mTLS, HTTP/2,
and restart-certificate loopback verification on Ubuntu 22.04 and 24.04.

### Fixed — typed JSON extractor shares the 2 MiB decoder limit

`@web.extract` for `@web.Json[T]` now delegates to `Request::json()`, so
oversized JSON bodies return 413 consistently and decoding follows the
same UTF-8, JSON, and shape error mapping.

### Added — constrained path segments in route patterns

Route patterns accept `{id:\d+}` (ASCII digits) and `{name:\w+}` (ASCII
letters, digits, underscore) as closed, linear-time constraints. They
match the canonical segment, reject unknown specs at compile time,
validate reverse routing values, participate in conflict coverage, and
export a JSON Schema `pattern` for named dynamic OpenAPI GET paths.

### Added — HS256 JWT bearer middleware

`middleware.jwt_hs256` verifies HS256 tokens with constant-time signature
checks, validates exp/nbf/iat/issuer/audience and the subject claim with
optional positive leeway, rejects non-HS256 algorithms and crit headers,
and writes the subject into request extensions. Missing or invalid tokens
return 401 with a Bearer challenge.

### Added — Redis fixed-window rate limiter middleware

`middleware.redis_rate_limit` and `redis_rate_limit_identity` enforce a
shared fixed window with an atomic Lua script, return 429 with a
rounded-up whole-second `Retry-After`, and choose fail-closed (503) or
fail-open behavior explicitly. Invalid configuration returns None; the
live test skips when no Redis is configured.

### Improved — documented database provider versions and CI pin

The `db` CI job now pins Ubuntu 24.04 (system SQLite 3.45.x), and
`COMPATIBILITY.md` records the verified SQLite behavior and provisioned
PostgreSQL 16 / MariaDB 10.11 services.

### Improved — refreshed end-to-end throughput and idle-memory measurements

`docs/PERFORMANCE.md` now records the 2026-12-18 WSL2 runs of the release
hello example: 4,614/10,402/9,718 requests across concurrency 1/8/64 with
0.137–0.200 ms server CPU per request, and 25.6–25.9 KiB per idle keep-alive
connection from 100 to 1,000 connections. These remain single-host
measurements, not capacity guarantees.

### Improved — absolute coverage gate covers sixteen packages

The instrumented-point 80% floor now also covers `db`, `db/schema_codegen`,
`db/sqlite_codegen`, `i18n`, `middleware`, `observe`, `openapi`, `resource`,
`sse`, `template`, `testkit`, and `util`, in addition to `http`, `router`,
`validation`, and `web`. Each floor records its instrumented point count.

### Fixed — scalar aggregate HAVING uses PostgreSQL style only

`Select::aggregate` and table-wide `count_distinct` reports keep HAVING
for `Dollar` (PostgreSQL) placeholder style. `Question` style rejects
`having`, `having_null`, and `having_not_null` with `DbError::Invalid`
unless the query has an explicit `group_by`, because SQLite rejects HAVING
without GROUP BY.

### Added — Check aggregate results for NULL

`Select::having_null` and `having_not_null` filter named aggregate results
after grouping, without removing input rows or binding a threshold.


### Added — Strict optional typed reads for SQLite

`Statement::optional_typed` decodes zero or one row and reports duplicates
before decoding, while `one_typed` continues to return the first row.


### Added — Check generated SQLite model freshness

`shanhai.py generate --check FILE` compares an existing model with freshly
generated source without changing either input. It exits 3 on a byte
difference, including one found after a reviewed copy-only schema migration.

### Added — Workspace change exit status

`shanhai.py workspace-plan --exit-code-on-change` exits 3 when any listed
module has tracked changes. The JSON report and default exit status are
unchanged.

### Improved — Start Tasks development from any directory

The Tasks generator prints a copyable `dev` command with quoted absolute
paths, and its API example distinguishes the development token from the
manual-run token. From a generated project root, use `dev . --port PORT` to
select the current project.


### Added — Foreground Tasks development loop

`shanhai.py dev PROJECT --port PORT` builds a trusted generated Tasks starter
in private storage and watches its application sources. Failed builds leave
the last good IPv4 loopback process running. A successful rebuild restarts
that process and can briefly interrupt requests. State and the development
token are disposable for the duration of the command.


### Added — Apply reviewed SQLite migrations to a new disposable copy

`shanhai.py migrate --review-copy` binds a migration plan and snapshot to one
new destination. `--apply-copy` requires that review's digest, runs trusted SQL
on a private working copy, and publishes a new file without overwriting.
Default preview is unchanged; there is no in-place apply or rollback.

### Added — Read-only SQLite migration preview from the unified CLI

`shanhai.py migrate` compares explicitly listed SQL files with the existing
ledger of a quiescent local SQLite snapshot. It prints the verified pending
suffix as JSON, and refuses drift or missing ledger metadata. Default preview
does not apply or roll back migrations.

### Added — Generate a SQLite model from the unified CLI

`shanhai.py generate` previews a typed model for one `STRICT` table copied
from an explicit stable local SQLite snapshot. Use `--output` to save a new
source file. Generation does not open the original database with SQLite,
run migrations, or overwrite an existing path.

### Verified — TLS certificate replacement after restart

An independent HTTPS client verifies and compares the configured certificates
before and after a listener restart. This does not test hot reload.

### Documented — Role-gated HTML report

A checked example composes an application-owned bearer verifier, a route-group
role policy, and an escaped template. In-process tests distinguish 401, 403,
and verifier outages from private HTML rendered with `Cache-Control: no-store`.

### Added — Explicit MySQL request transactions

Buffered HTTP handlers can return an explicit commit or rollback decision on
one borrowed MySQL connection. HTTP status does not select the transaction
outcome; deferred responses are rejected. Connector calls remain synchronous.

### Added — Bounded cleartext HTTP/2 POST

An opt-in caller-owned exchange sends one buffered body up to 16 KiB.
Default Client transport and retry behavior are unchanged.

### Documented — JSON request and response media checks

A checked handler example separates the transport's route body cap, the
request `Content-Type`, response `Accept`, and typed JSON decoding, with
in-memory HTTP/1.1 examples for 413, 415, 406, and 400.

### Added — MySQL raw result bytes

Read exact positional result bytes on the existing text protocol and distinguish
empty values from SQL NULL. A local example demonstrates both.

### Added — Explicit named-route OpenAPI documents

The OpenAPI package documents selected named static GET and JSON POST, PUT,
and PATCH routes from explicit parameters, request bodies, and response
descriptions or schemas. A declared JSON object contract can supply request
body schema and be used separately for validation. A named dynamic GET can
produce a single path-parameter fragment. No handler behavior is inferred
or enforced.

### Added — Plain HTTP forward response delivery planning

The pure client planner distinguishes informational, bodyless and
bounded fixed-length responses, and reports unsupported framing without
reading a body or opening a connection.

### Added — Buffered plain HTTP forward responses

The pure client decoder combines the response head and delivery plan to
return an exact borrowed body and consumed boundary. Short prefixes remain
incomplete; informational replies and body sizes are bounded. No connection
or transport is added.

### Added — Single HTTP forward exchange on caller-owned callbacks

A plain HTTP GET or HEAD can run once over caller-supplied write and read
callbacks with one deadline, bounded reads, and explicit incomplete-response
EOF. The caller owns the stream and receives any buffered unread bytes.
Direct client routing is unchanged.

### Added — Owned forward HTTP transport integration

An optional native integration acquires a caller-provided server transport
for the configured proxy only. One deadline covers acquisition, writing and
reading; the owned channel closes on success or failure. No socket connector
or change to direct client routing is included.

### Added — Explicit numeric native TCP connect

`server.TcpTransport::connect_numeric` opens a single numeric peer with an
explicit connection deadline and returns the buffer-preserving transport.
A caller can use it for an explicitly configured plain HTTP proxy without
DNS, discovery, retry, or a change to direct client routing.

### Added — Bounded HTTP/1.x response-head decoding

The pure HTTP codec now reads a response's version, status and fields from
a byte prefix. It reports the consumed head length without consuming body
bytes or opening a connection.

### Added — Plain HTTP forward-proxy request heads

A pure writer can encode a bodyless GET or HEAD request for an explicit
forward route, with one destination Host field. The writer does not send it.

### Added — Plain HTTP forward-proxy planning

The client package can prepare the proxy authority, destination Host value
and absolute-form request target separately. This does not add a proxy
transport or change direct requests.

### Added — Local rebuild planning

The development input tool can compare a saved snapshot with the current
module and report which tracked paths changed, without running a build.
The optional `--exit-code-on-change` distinguishes a valid changed plan from
a scan or baseline error in shell workflows without changing its JSON.
Snapshot capture stays within the baseline byte limit and rejects a scan
that no longer contains the root module manifest.
It also identifies legacy-only `moon.pkg.json` packages before emitting a plan.

### Added — Test-aware local input plans

`inputs --include-tests` tracks MoonBit test and doctest source files in an
explicit test-aware snapshot. `workspace-plan --include-tests` applies this
scope to each listed module. A build-only baseline is not compared to a
test-aware one, and both commands only report changes without running tests.

### Added — Tasks starter environment preflight

The Tasks starter accepts `--check-config` to validate its startup environment
without opening SQLite or binding a listener. Unknown arguments are rejected
rather than starting the service. A separate read-only Tasks project check
verifies the generated workspace link to the local checkout and can include
an optional tracked-input rebuild plan.
It can also render the frozen check and test command arguments without
starting either command.

### Added — Tasks SQLite runtime preflight

The packaged Tasks binary accepts `--check-sqlite` to exercise `libsqlite3`
with a single in-memory query, separately from `--check-config`. It needs no
service credentials, database file, or listener.

### Added — Deployment launcher configuration preflight

The Tasks deployment launcher accepts only the normal startup or the existing
`--check-config` mode. The systemd example validates the service credential
and environment before running the listener; the Docker example documents a
configuration-only invocation without a network or writable state mount.

### Added — Tasks starter dependency preflight

`tasks-check --dependency-plan` compares the app's declared Shanhai version
with the linked checkout. It reports local version drift separately from a
missing or ambiguous Shanhai import and does not resolve or change dependencies.

### Added — Tasks scaffolding from the unified development CLI

Use `scripts/shanhai.py new DESTINATION` to create the existing Tasks starter.
The standalone generator remains supported; neither command starts the app.

### Added — Read-only development command front end

`scripts/shanhai.py` exposes the existing `inputs` and `tasks-check` commands
with shared help, JSON and exit behavior. The standalone scripts still work.
`workspace-plan` combines the same bounded comparisons for up to four
explicit module and snapshot pairs, without discovering or building them.
`version` reports the local checkout declaration used by Tasks generation.

### Fixed — Retry after a Tasks starter preparation failure

The generator stages files before creating the destination, so a source or
preparation error no longer leaves a partial project that blocks a retry.
A destination created by another process during preparation is left intact.

### Changed — Linux-only support for the native runtime

Linux is the only officially supported OS for running and deploying native
services. Native builds on other operating systems are unsupported. Selected
Wasm library targets are unchanged.

### Fixed — early EOF in known-length custom payloads

`Payload::read` now reports a bad length when a custom reader ends before
delivering the declared bytes instead of accepting a truncated body.

### Fixed — trailing line endings in streamed multipart files

The streaming multipart reader preserves a trailing CRLF in uploaded file
content instead of removing it with the delimiter.

### Fixed — subsecond disk file validators

Disk file ETags now include the available subsecond modification time.
Last-Modified remains a whole-second HTTP date.

### Fixed — SSE finish errors remain visible

Catching a sink finish error to clean up an SSE producer no longer makes the
response report success. The end operation is not retried.

### Added — preserve JSON number spelling on request

`Request::json_value_with_number_repr()` retains the original number text
for forwarding or application-specific decoding, without changing
default typed JSON extraction.

### Added — checked Redis cache invalidation

`RedisCache::delete_checked` reports whether a key was removed and propagates
invalidation errors. The existing best-effort cache delete is unchanged.

### Added — checked Redis cache lookup

`RedisCache::get_checked` distinguishes a missing key from a failed read
without changing existing best-effort cache callers.

### Fixed — removing and replacing Set-Cookie

Response header mutations now include lines queued by `set_cookie` when the
field being removed or replaced is Set-Cookie.

### Fixed — idempotent local object removal

Local storage treats a missing object as success in the removal itself,
rather than checking existence and then making a separate removal call.

### Fixed — local storage read outcomes

Local reads now distinguish a missing object from other read failures
without a separate existence check.

### Fixed — route guard list ownership

Registration now snapshots the guard list. Reusing a list to register another
route no longer changes the earlier route's descriptors or diagnostic count.

### Fixed — invalid calendar dates in HTTP-date parsing

All three supported HTTP-date formats reject impossible days of the month
rather than rolling them into a later month.

### Fixed — cancellation between cache-aside stages

Cache-aside helpers preserve cancellation if a backend or loader returns
after cleanup, rather than continuing to load or store a value.

### Added — in-process streamed upload fixtures

TestKit's `with_body_chunks` supplies a fresh request body stream on each send,
without opening a socket or simulating HTTP transport framing.

### Fixed — split If-Match validators

Static files and embedded resources now consider strong ETags across all
If-Match field lines before returning a precondition failure.

### Fixed — S3 multipart completion errors in HTTP 200

Multipart completion reports a typed refusal when S3 sends an error
document after the initial successful HTTP status.

### Fixed — opaque IDs in S3 multipart operations

Part uploads, completion, and abort preserve opaque upload IDs when
encoding their query parameters.

### Fixed — quoted ETags in S3 multipart completion

Multipart completion writes ETags as XML text while retaining the
original quoted value.

### Fixed — failed chunked response writes

HTTP/1.1 drops the connection without a success terminator if a chunk write
fails, even when the producer catches the error to clean up.

### Fixed — HTTP client connection deadlines

The per-attempt deadline now includes acquiring the connection as well as
sending the request and reading the response.

### Fixed — fragment-only client redirects

A fragment-only redirect keeps the current path and query. URL fragments
are ignored when resolving the scheme and path to send.

### Changed — form and query component decoding

Form decoding handles plus signs and percent escapes in the same byte pass
while keeping the existing decoding and diagnostic behavior.

### Fixed — S3 listing prefixes

S3 listings encode decoded prefixes consistently in the request URL and
signature, including spaces, Unicode, plus signs and literal percent signs.

### Fixed — S3 listing key text

S3 listings now return decoded XML key text, so object names containing
characters such as ampersands can be reused in later storage operations.

### Added — opt-in trace context in access logs

`logger_with_trace_context` includes the active trace and span IDs when
wrapped inside tracing. Existing logger formats are unchanged by default.

### Changed — bounded Unicode length validation

String length validation skips counting code points when the UTF-16 storage
length already settles the result. Unicode semantics and error args are unchanged.

### Fixed — local cache TTLs use elapsed time

Wall-clock adjustments no longer change the lifetime of timed `Lru` entries.
When the elapsed clock reports an invalid reading, the local cache will
not serve or store timed entries. Redis and entries without expiry are unaffected.

### Fixed — buffered static file range read failures

A failed file open or short read now returns the existing read error response
instead of a successful partial-content response with missing bytes.

### Fixed — nested resource pack budgets

The resource-pack CLI now counts assets in all subdirectories toward the same
total byte and entry limits in generation and check modes.

### Changed — multiline SSE serialization

SSE writes each data line into the event buffer without an intermediate array
of copied lines. Payload formatting and the single sink write per event are
unchanged.

### Fixed — PostgreSQL migrations with a UTF-8 BOM

The runner accepts one leading BOM when executing SQL while retaining it
in the original migration checksum.

### Fixed — HTTP/3 example startup exit status

The HTTP/3 example now exits nonzero on invalid configuration or startup
failure, including missing libquiche or a UDP bind error.

### Fixed — relocatable minimal starter

`sh scripts/new-project.sh ../my-service my/service` now uses a relative
workspace path for sibling checkouts such as `shanhai-web/`. Moving the
pair together no longer breaks the generated project.

### Fixed — README images in module archives

Module packages now include the README banner and request-flow diagram;
the rest of the repository docs and examples remain excluded.

### Added — render HTML templates as UTF-8 bytes

`Template::render_utf8` keeps the existing escaping rules and supplies bytes
directly to response bodies and caches.

### Changed — ordered language fallback

Wildcard language negotiation returns the eligible default or first eligible
locale without building a list. Concrete descendant matching skips unrelated
locales before checking refusals.

### Changed — indexed language negotiation

`Catalog::negotiate` now looks up exact and parent locales in the catalog's
existing message index. Only more specific matches and wildcards still need
catalog order. Run `moon bench i18n --target native --release` to compare
exact and parent hits with two and 256 locales.

### Fixed — completed SQLite statements stay complete

Manual `step` calls no longer restart a statement after `Done` without an
explicit reset. High-level statement methods still reset for reuse.

### Fixed — locating SQLite typed row decode errors

`Statement::all_typed` reports the rejected row’s one-based result position.

### Added — same-execution insert IDs for MySQL/MariaDB

`Conn::execute_with_insert_id` returns the first affected-row count and
its optional connector-reported ID without sending a second query.

### Added — positional result mapping for MySQL and MariaDB

`Conn::query_map` decodes ordinary positional text rows into application
types after the underlying query has drained its results.

### Added — typed custom PostgreSQL queries

`Conn::query_typed` decodes a bound result with the same portable
`RowDecoder` trait used by SQLite.

### Added — explicit placement of NULL values in query sorts

`Select::order_by_nulls` puts NULL values first or last on SQLite 3.30+
and PostgreSQL without changing existing default ordering.
`Select::order_by_output_nulls` does the same for a projected label,
including a nullable aggregate, without changing its name or the count query.

### Added — source aliases in SELECT queries

`Select::from_as` names the source table for structured projections,
filters and joins, including their matching counts.

### Added — distinct values in structured SQL reports

`Select::count_distinct` adds a named count of distinct non-NULL values
to a grouped or table-wide report.

### Added — structured table-wide aggregates

`Select::aggregate` renders named aggregate projections without
`GROUP BY`, including one report row on empty input before
`HAVING` or pagination.

### Fixed — reused INSERT row buffers

The query builder snapshots input columns and values at each
`Insert::set` or `Insert::row` call. Reusing a caller array no longer
changes bindings in an existing insert.

### Fixed — short graceful shutdown deadlines

The drain watchdog caps each wait at the remaining time and counts time
already elapsed, so a short deadline is not rounded up to the polling interval.

### Changed — histogram bucket lookup

`Registry::observe` stops at the first matching bound instead of scanning
the rest of the histogram. Inclusive bounds and overflow placement are
unchanged.

### Added — OTLP trace export acknowledgments

`export_spans_report` distinguishes an empty batch, full acceptance, partial
acceptance and an unrecognized acknowledgment. `export_spans` is unchanged.

### Added — OTLP metric export acknowledgments

`export_metrics_report` reports a collector's rejected data-point count
and optional warning without changing the status-only `export_metrics`.

### Fixed — OTLP metric histogram export budget

`export_metrics` now honors `ExporterConfig.max_points` per histogram
series. Above the finite-bound limit, count and sum are still exported
without the bucket distribution.

### Changed — work for unsampled HTTP spans

Tracing still propagates unsampled context to handlers but skips building
attributes and finishing a span that will not be recorded.

### Fixed — buffered span attributes

`SpanBuffer::push` now snapshots each accepted span's attributes. Reusing
an attribute array no longer changes earlier spans awaiting export.

### Fixed — SQLite bind diagnostics

When a bind fails, the adapter reports the owning connection's SQLite
diagnostic instead of reusing an unrelated connection's previous error.

### Fixed — ambiguous PostgreSQL typed insert results

`PgTable::insert_get` and `insert_validated` now reject multiple
`RETURNING` rows before calling the decoder. Use `insert_get_atomic`
if a decoding error should roll back the write.

### Fixed — SQLite writes after an implicit rollback

If SQLite rolls back a transaction before its callback returns, later
work in that callback is rejected instead of running in autocommit mode.
The connection remains usable after the callbacks unwind.

### Fixed — signed zero in PostgreSQL floats

Bound floating-point parameters preserve negative zero when written to
PostgreSQL floating-point columns.

### Added — all-default inserts on typed tables

Pass an empty assignment list to `Table::insert` or `PgTable::insert`
to insert one default-filled row and return its SQLite rowid or
PostgreSQL integer key, respectively.

### Fixed — empty typed server-sent events

An SSE event with an explicit kind and empty data is dispatched even when
it includes a comment. Comment-only keep-alives remain silent.

### Fixed — ambiguous typed key lookup

SQLite and PostgreSQL `find` calls reject a nonunique key match instead
of decoding an arbitrary row.

### Added — typed existence checks

`Table::exists_where` and `PgTable::exists_where` check for any matching
row with the same predicates as `count_where`, without counting or
decoding rows. Both tables also accept nested AND, OR and NOT conditions
through `exists_filter`. Use `exists_filter_sql` to render the query directly.

### Added — checked SQLite preparation

`Conn::prepare_one` rejects uncompiled SQL after the first statement
without preparing it. `prepare` and `exec` retain their existing
behavior.

### Fixed — SQLite prepared statement lifecycle errors

`Conn::prepare` reports when the input has no statement. Binding,
resetting, or stepping a finalized statement reports that it was finalized,
without reusing a diagnostic from an unrelated SQLite operation. An
SQLite error during statement reset, including a deferred constraint
failure after a provisional RETURNING row, reports the actual cause.
Prepared statements no longer execute after their owning connection closes;
they can still be finalized.

### Fixed — PostgreSQL escape string literals

The SQL splitter recognizes `E'…'` and `e'…'` literals, including
newline-separated continuations, without changing ordinary quote rules.

### Fixed — PostgreSQL trailing SQL comments

The statement splitter no longer counts comment-only chunks as separate
statements. Simple queries accept a trailing note after the semicolon
and still reject genuine multi-statement input.

### Added — ordering by explicit output labels

`Select::order_by_output` sorts a `columns_as` query by its exact labels
on SQLite and PostgreSQL, including DISTINCT queries. Use output or
source ordering, not both on the same query. Grouped queries can use the
exact projected key or aggregate label without renaming result columns
or changing the unpaged count.

### Fixed — PostgreSQL typed write key names

`PgTable::insert`, `update`, `delete`, `update_get` and `delete_get`
reject a declared key name longer than 63 ASCII bytes before execution
so the server cannot silently truncate it. SQLite, ordinary reads and
explicit filters are unchanged.

### Fixed — PostgreSQL rollback cleanup

If transaction rollback or its cleanup release fails, PostgreSQL closes
that connection instead of treating it as reusable. The original error
still propagates.

### Added — opt-in atomic insert decoding

`Table::insert_get_atomic` and `PgTable::insert_get_atomic` require one
decoded RETURNING row before committing. A missing or rejected result
rolls back the write. Existing insert methods are unchanged.

### Fixed — PostgreSQL bytea escape output

Typed PostgreSQL rows now decode both hex and escape-formatted `bytea`
as bytes. Raw text results and the fallback for malformed data are
unchanged.

### Fixed — PostgreSQL typed write target length

`PgTable` rejects assignment targets longer than 63 ASCII bytes. Use
the actual column name if a write previously relied on PostgreSQL's
identifier truncation. Read projections, filters and the general query
builders keep their existing behavior.

### Added — return the deleted row by key

`Table::delete_get` and `PgTable::delete_get` decode a guarded DELETE's
RETURNING result and roll back if multiple rows are returned or the
decoder rejects the row.

### Added — return the updated row by key

`Table::update_get` and `PgTable::update_get` decode one guarded UPDATE's
RETURNING result. No returned row gives `None`. A multiple-row result
or decoder rejection rolls back the write.

### Added — explicit SELECT output labels

`Select::columns_as` names projected columns on SQLite and PostgreSQL,
so self-joins can return distinct labels for same-named columns. DISTINCT
counts keep the unpaged aliased projection.

### Added — strict SQLite batch inserts

`Table::insert_many_strict` uses `INSERT OR ABORT` so schema conflict
policies cannot replace an existing row or roll back the outer
transaction. Existing `insert_many` behavior is unchanged.

### Fixed — PostgreSQL grouped result names

PostgreSQL grouped queries and counts reject grouping key names or
aggregate aliases longer than 63 ASCII bytes instead of silently
truncating labels. SQLite rendering is unchanged.

### Fixed — PostgreSQL insert key decoding

`PgTable::insert` returns the integer key when PostgreSQL folds the
unquoted key name. It requires one returned row with one column.

### Added — read-only migration status

SQLite and PostgreSQL `migration_status` compare the supplied SQL to the
existing ledger without applying steps or backfilling checksums. The
report includes both pending and ledger-only versions.

### Added — atomic updates by integer key

`Table::update_many` and `PgTable::update_many` bind different values for
each distinct key. Missing or nonunique matches and failed statements roll
back the entire batch, with a savepoint inside a transaction.

### Fixed — MySQL value encoding

The text adapter now checks the client's escape result before completing
a quoted string. Invalid lengths raise `MysqlError::Encode` without sending
the query.

### Added — self-joins and role aliases

`Select::inner_join_as` and `Select::left_join_as` give an incoming table a
validated alias so queries and their counts can use the same table in
several roles.

### Added — opt-in update validation

`Table::update_where_validated` and `PgTable::update_where_validated`
validate just the proposed SET fields and return structured violations
or the affected-row count. Both require an explicit write guard.

### Added — opt-in insert validation

`Table::insert_validated` and `PgTable::insert_validated` check the proposed
row with a callback and return either structured violations before any
database call or the row decoded through `RETURNING`.

### Fixed — ignored SQLite inserts

`Table::insert` now raises `DbError::Step` when SQLite skips a row instead
of returning a previous insert's rowid. Use `upsert` with `DoNothing` for
an explicit key conflict that should return zero affected rows.

### Added — aggregate filters

`Select::having` compares named grouped aggregates to bound values. Pages
and unpaged counts apply the same comparisons on SQLite and PostgreSQL.

### Added — UPDATE and DELETE results

The query builders now support `returning` and `returning_columns` for
updated and deleted rows on SQLite 3.35+ and PostgreSQL.

### Added — column equality joins

`Select::inner_join` and `Select::left_join` match qualified columns without
raw expressions. Pages and unpaged counts retain the same joins and filters.

### Added — grouped aggregates

`Select::group_by` projects named counts, sums, averages, minima and maxima
over validated grouping keys. `to_count_sql` counts the unpaged result groups.

### Fixed — duplicate SQLite migration ledger versions

The runner stops on an ambiguous version in a legacy ledger instead of
treating whichever record it sees first as authoritative.

### Fixed — concurrent PostgreSQL migrations

Migration runners now lock ledger setup and recheck each version under a
transaction-scoped advisory lock at READ COMMITTED. A skipped ledger write
fails its step instead of reporting success. An actual PostgreSQL server
error in the step or ledger write preserves its SQLSTATE and message.

### Added — keyed upserts

SQLite and PostgreSQL tables can insert one row or handle a key conflict
with `DoNothing` or `UpdateColumns`. Values are bound once; updates name
only explicitly supplied non-key columns.

### Added — distinct query results

`Select::distinct()` returns unique projected rows. Its `to_count_sql`
counts the full distinct result before pagination, including NULLs and
multi-column combinations.

### Added — grouped filters on typed tables

SQLite and PostgreSQL tables now support `list_filter`, `count_filter`,
`update_filter` and `delete_filter` with a reusable `Filter`. Existing
predicate-list APIs remain unchanged.

### Fixed — SQLite migration races

SQLite runners now serialize migration ledger upgrades and recheck each
version under the step's writer lock. A concurrent startup no longer
replays an already committed step or adds the checksum column twice.

### Added — atomic typed batch inserts

`Table::insert_many` and `PgTable::insert_many` insert rows with identical
ordered columns through one parameterized INSERT. A failed or skipped row
rolls back the batch. Oversized batches are rejected before rendering.

### Fixed — MySQL/MariaDB routine result cleanup

The driver consumes all results from a routine so the connection can run
another query. The first result still determines the returned rows or
affected count. Errors in later results are no longer ignored.

### Fixed — reused IN predicate arrays

SELECT, UPDATE and DELETE builders retain their captured `In` values
even when the caller reuses the original array for a new query.

### Added — grouped database filters

`Select`, `Update` and `Delete` now accept `where_filter` for nested AND, OR
and NOT expressions. Values remain parameters; the `Predicate` cases and
existing flat filters are unchanged.

### Added — nested SQLite transactions

`Conn::transaction` now uses a savepoint inside an existing transaction.
An inner block can fail without losing earlier work, and only the outer
transaction commits the changes.

### Fixed — declared write columns

`Insert` and `Update` now reject qualified or repeated assignment targets.
`Table` and `PgTable` reject undeclared assignments before executing SQL.
**Migration:** add each field you write (including an explicitly assigned
key) to the constructor's `columns` and use its exact spelling. An empty
projection enables no writes by assignment. Filters need not be projected.

### Added — in-process application testing

The dependency-free `testkit` package runs real routes and middleware without a
socket, with reusable request fixtures and bounded finite response capture.
The generated Tasks backend uses it for authentication and CRUD tests. Keep
wire protocols and live backing services in separate integration tests.


### Fixed — HTTP/2 response field framing

Large response field blocks are split into HEADERS and CONTINUATION frames
that fit every HTTP/2 peer's advertised frame limit. The server also
advertises its existing decoded request field limit in its initial SETTINGS.

### Added — standalone backend starter

`python3 scripts/new.py ../my-api` creates a separate MoonBit workspace with
an authenticated tasks API, a SQLite migration, health endpoints, and tests.
The local path dependency lets the generated service build without a registry.

### Fixed — HTTP/1 uploads and response metadata

- Streaming requests now receive decoded body bytes under the route cap and
  read deadline. Early returns close unread connections; complete reads
  preserve the subsequent request. The direct peer address and guard context
  are available to the handler throughout a routed request.
- Gzip respects combined encoding preferences and preserves the semantics of
  existing response validators and integrity metadata.
- Access logs record a known stream size without starting the producer and
  omit the size for an unknown-length stream.
- The dispatch benchmark calibrates runs to the timer resolution instead of
  dividing by an elapsed time rounded to zero.

### Fixed — absolute-form requests keep the query separate

An absolute request-target with no path now routes to `/`, even when its
query contains a slash or a question mark (RFC 3986 and RFC 9112).

### Fixed — server OPTIONS, SQLite pool reuse, and WebSocket compression

- `OPTIONS *` answers for the server without dispatching the root route.
  Ordinary `OPTIONS` and method selection give route guards their captures.
- A pooled SQLite connection rolls back unfinished work before reuse. Duplicate
  or foreign returns do not create duplicate loans or corrupt pool accounting.
- WebSocket compression negotiates no context takeover in both directions,
  matching the stateless implementation and accepting repeated valid messages
  on the same connection.

### Added — first-party SSE responses and request correlation

- `sse.response` builds an event-stream response, supports configurable
  heartbeats and orderly termination, and works with Last-Event-ID replay.
- `middleware.request_id()` generates a per-request identifier by default.
  Raw internal error details are opt-in for access logs; the elapsed-time
  clock and a custom line sink are available for operational use.

### Fixed — PostgreSQL loan boundaries and HTTP/2 request metadata

- The PostgreSQL pool reserves slots before any asynchronous open and bounds
  startup. An aborted transaction cannot report a successful commit, including
  when a callback catches a database error or returns from a savepoint.
- Split HTTP/2 Cookie fields are joined as required by RFC 9113. Buffered and
  streaming requests preserve the peer and guard context from one route match.

### Fixed — TLS negotiation, HTTP/2 flow accounting, and database cancellations

- TLS loads PEM certificate chains, preserves client-certificate trust across
  SNI contexts, and follows ALPN negotiation when there is no shared protocol.
- HTTP/2 acknowledges each SETTINGS frame in order and accounts for the wire
  size of padded DATA. Valid trailers finish an existing request and advance
  HPACK, without turning trailer metadata into request headers.
- A PostgreSQL query owns one complete protocol cycle. Cancellation or loss of
  that connection retires it rather than handing an unfinished reply to a
  later caller. SQL errors that complete the cycle remain recoverable.

### Fixed — HTTP authority validation and database driver efficiency

- All HTTP/1.1 request forms validate the original Host field before
  applying the routing authority. Bracketed IP literals remain usable,
  and HTTP/1.0 may still omit Host.
- PostgreSQL frame decoding does not repeatedly copy an incomplete body.
- MariaDB Connector/C receives seconds, not milliseconds, for connection
  timeouts. Positive fractional seconds round up to its supported granularity.
- In-process tests distinguish an unsupported upgrade, an invalid limit,
  bodyless statuses, and a write after a producer has ended.

### Added — typed filtered reads and bounded QUIC lifecycle

- The SQLite and PostgreSQL tables share one predicate model for filtered
  pages and counts. Values remain bound parameters, and a negative pagination
  value is rejected. The Tasks starter demonstrates a bounded filtered list.
- HTTP/3 uses an exclusive UDP listener, bounds active connections, and handles
  expiry and cleanup with the libquiche adapter's verified ABI.

### Added — validation rules and portable conformance gates

- First-party value rules cover presence, Unicode-scalar string length,
  inclusive integer ranges, and exact membership. The starter uses the same
  rules and 422 envelope as downstream handlers.
- CI runs WebAssembly unit tests in addition to typechecking. An independent
  HTTP/1.1 client checks HEAD framing and persistent request reuse,
  absolute-form targets, and server-wide versus resource OPTIONS.

### Fixed — independent HTTP/3 stream progress and live database gates

- HTTP/3 response tasks can yield while the UDP loop reads the next request.
  Flow-controlled sends retain the unsent suffix. A real HTTP/3 client tests
  concurrent reads during an SSE response, resumption, and buffered uploads.
- Explicit PostgreSQL and MariaDB live test settings now make connection
  failure a test failure. MariaDB test tables are connection-local temporary
  fixtures; PostgreSQL TLS assertions inspect the actual session.

### Fixed — independent HTTP/2 request streams

A slow or partial upload no longer blocks later request streams. Each request
uses its own route cap, and a streaming handler can consume bytes before the
peer ends the request. CI checks two interleaved uploads and a duplex response
with an independent HTTP/2 client.

### Fixed — HTTP/2 interim responses and shared send credit

An HTTP/2 route answers `Expect: 100-continue` before waiting for request DATA,
including when no content length was supplied. Normal buffered and streaming
responses reserve the current connection and stream credit inside the write
lock, so concurrent writers cannot both spend the same window.

### Fixed — observability and integration checks

- Prometheus metrics emit one type declaration per family and group the
  family's labelled samples together, including histogram buckets. The
  middleware example exposes the registry at `/metrics`.
- The HTTP/3 smoke decodes status, media type, and complete response bodies
  within a deadline rather than searching raw stream bytes.
- An explicitly configured S3-compatible test endpoint no longer skips on
  connection failure. Its tests use disposable, uniquely named objects.
- Redis avoids repeatedly taking immutable snapshots while a fragmented bulk
  reply arrives, while continuing to enforce the wire-byte limit.

### Fixed — listener deadlines, route literals, and metrics

- Protocol detection spends the same header deadline as parsing, and
  nonpositive connection limits fail before accepting traffic.
- Raw legal punctuation in a literal path and its canonical percent spelling
  resolve to the same route, while encoded separators remain within a segment.
- Request metrics balance active dispatches and streaming producers even when
  HEAD, a bodyless status, or cancellation prevents a producer from running.
- Redis limits each buffered reply to 64 MiB of RESP framing and payload by
  default; deployments using larger values can opt up with `max_reply_bytes`.

### Fixed — transport, Redis pool, and minimal scaffold

- HTTP/1 response framing remains correct for unknown-length HEAD responses
  and HTTP/1.0 streams. A failed or incomplete producer terminates the
  connection rather than dispatching another buffered request.
- The TLS listener releases accepted transports, sessions, and owned contexts
  on timeout, shutdown, and startup failure.
- Redis operations have explicit deadlines, and the pool accounts for dial
  reservations, cancellations, and sockets returned after shutdown. Errors
  from pooled operations no longer look like successful calls.
- The minimal backend scaffold rejects invalid configuration at startup and
  is checked alongside the complete Tasks starter.

### Fixed — cache variation and bounded reads

- Compression, CORS, and localization retain existing `Vary` dimensions,
  including a wildcard, so shared caches do not mix response variants.
- A CORS preflight and an ordinary `OPTIONS` request are handled separately;
  credentials are advertised only for allowed origins.
- The in-process cache honors disabled capacity, reclaims expired slots before
  live entries, and does not wrap exceptionally large positive TTLs.
- HTTP/2 body payloads honor the handler's requested read size. The driver
  still buffers the body under the matched route's cap.

### Added — one implementation per duplicated rule

Four rules had two copies each, and each pair could drift apart:

- `util.escape_html` — `template` and `files` both escaped the same five
  characters. `template.escape_html` keeps its signature and delegates, so no
  call site changes.
- `util.strip_mount_prefix` — `files` and `resource` both stripped a mount
  prefix, with a parity test pinning the two copies together.
- `util.now_secs` — `cache`, `middleware.session`, `http.Response`, and
  `server` each turned epoch milliseconds into seconds.
- `db.column_name_error` — `db` and `db/postgres` each validated a column name;
  each driver now maps the message onto its own error type.

### Changed — internal duplicates removed

No public surface: the `db/postgres` wire codec is one `write_i32`/`read_i32`
pair instead of three private copies and four inlined shift chains, `observe`
encodes the OTLP `resource` once, `client` asks `@http.Method` whether a verb is
idempotent, and the two load scripts share `scripts/load/common.py`.

## 1.1.0 — 2026-12-11

This release closes the gaps that separated 1.0 from a framework you would run
behind production traffic: localization, validation, embedded resource packs,
distributed tracing, server-side session revocation, typed-table writes with
migrations on both SQLite and PostgreSQL, graceful shutdown, and streaming for
both responses and static files. No public signature breaks: the one change a
1.0 deployment must plan for is the session cookie, which now carries
`iat`/`exp` inside its HMAC-SHA256 signature, so the old `payload.sig` format is
rejected and existing sessions re-authenticate once. Each behavior change below
names what it affects.

### Added — a streaming response can declare its length

`web.Response::stream` takes an optional `length`, and
`web.Response::stream_length` reads it back:

```moonbit
///|
let res = @web.Response::stream(producer, length=size)
```

A stream without a length is framed with a chunked coding, so the server
cannot say anything about the body size before the producer runs. With a
length, the HTTP/1.x driver frames the body with `Content-Length` instead of a
chunked coding, and the HTTP/2 and HTTP/3 drivers synthesize the same field.
The parameter is optional, so every existing call site keeps compiling.

`Response::content_length` is unchanged: it still describes the in-memory
body, and a stream has none. `stream_length` is a new accessor rather than a
change to the old one, so nothing that reads `content_length` changes meaning.

`http.Response::write_head_with` no longer derives a second `Content-Length`
when the driver already supplied one through `extra`. A stream used to be
framed with the driver's length next to a `Content-Length: 0` from its empty
in-memory body, and two `Content-Length` fields are a framing conflict
(RFC 9112 §6.1) and a request-smuggling surface.

### Fixed — a `HEAD` request no longer runs a stream producer

A `HEAD` response describes the body a `GET` would return; the body itself is
not sent (RFC 9110 §9.3.2). The HTTP/1.x driver already skipped the producer
for a `HEAD` and for a bodyless status. The HTTP/2 and HTTP/3 drivers ran it
anyway, so a `HEAD` of a streaming route read the file and sent DATA frames
the client must not receive. All three drivers now use one rule
(`should_run_producer`), and a `HEAD` over HTTP/2 ends the stream with
`END_STREAM` and no DATA frame.

HTTP/3 has no test path in this repository and the CI job for it is skipped
without libquiche, so the HTTP/3 change is compile-verified only.

### Changed — a broken stream is closed (HTTP/1.x) or reset (HTTP/2)

A response that declared a length promised the peer exactly that many bytes.
When the body does not match — the producer failed, or the file was truncated
after its size was taken — the framing is broken:

- HTTP/1.x closes the connection. The next response could not be told apart
  from the remainder of this one.
- HTTP/2 resets the stream with `RST_STREAM(INTERNAL_ERROR)` and keeps the
  connection for its other streams.
- HTTP/3 has no stream-level failure mode, so a failure there is what it was.

A shutdown that cuts a stream short is not a failure: the connection close is
what tells the peer the response is incomplete.

### Added — `files` streams a file that is over the size threshold

`FilesConfig` gains a `stream_threshold` field, defaulting to one mebibyte
(`1048576L`). A body longer than the threshold is no longer read into memory:
the handler returns a stream whose producer opens the file, reads it in 64 KiB
chunks, and writes each chunk as it arrives. A body of exactly the threshold
is still buffered, so a compressible text file keeps being compressed per
request. Zero streams every non-empty body.

```moonbit
///|
let config = { ..FilesConfig::new("/srv/www"), stream_threshold: 0L, }
```

A `Range` request is streamed the same way when the range is over the
threshold. A request for several ranges whose parts together are over the
threshold falls back to the full representation, because a multipart body
cannot be streamed without knowing its boundary before the first byte, and a
server may ignore a `Range` (RFC 9110 §14.2).

**This is a breaking change.** `stream_threshold` is a new public field, so
downstream code that constructs `FilesConfig` with a full literal no longer
compiles. Code that uses `FilesConfig::new` or the update syntax
`{ ..config, ... }` is unaffected.

Two consequences are worth knowing:

- A streamed response is not compressed. `middleware.compress` skips streaming
  responses, so a text file over the threshold is sent uncompressed. Raise the
  threshold to keep compressible files in memory.
- The memory below the threshold is still per request: a body just under the
  threshold costs that much memory per concurrent request.

Two behaviours are known and unchanged:

- The access log records `0` bytes for any streaming response, sized or not.
  The logger reads `http.Response::content_length`, which describes the
  in-memory body, and a stream has none.
- A streamed response carries no `Content-Length` header of its own. The length
  travels in the response, and the driver synthesizes the field from it.
  Code that reads `response.inner().headers().get("Content-Length")` gets
  `None` on the streaming path; the buffered path is unchanged.

### Added — embedded resource packs

`resource` compiles a directory of assets into the binary. `Entry::new` derives
each entry's content digest; `Pack::new` copies and sorts the entries and
computes one pack digest, and `Pack::get` / `Pack::items` / `Pack::digest` read
it back (O(log n), a copy, and O(1)). `pack_handler(pack, prefix~)` serves a
pack with the `files` semantics it shares — sanitize (403), 404, ETag and
conditional requests (304/412), single ranges (206), 416 — while declaring
what compiled bytes cannot do: no `Last-Modified`, multipart ranges fall back
to the full `200`, no directory index, and a `405` with `Allow: GET, HEAD` at
the handler layer.

`scripts/resource_pack` (wrapped by `scripts/resource_pack.sh`) reads a
repository-relative source directory and emits `generated*.mbt` in a
`moon fmt` fixed-point shape, deletes stale generated files, and rejects
symlinks, invalid paths, and packs over 2 MiB per resource, 8 MiB in total, or
4000 entries. CI regenerates `examples/resource_demo` on every build; the
formatting gate catches a stale or hand-edited pack. `examples/resource_demo`
has a `verify` mode that compares the embedded bytes and pack digest against
the source directory.


### Added — distributed tracing

`observe` now carries request-scoped tracing alongside metrics.
`observe.tracing(buffer, sample_ratio~)` is a `Layer` that joins a strict W3C
`traceparent` (a single header, lowercase hex, non-zero ids) as a child span or
starts a sampled root, writes the current context to
`extensions["traceparent"]`, carries a valid `tracestate` as a comma-joined list,
and records `http.request.method`, `url.path`, and
`http.response.status_code` with 5xx mapped to `SpanStatus::Failure`. Sampling
decides roots only; children inherit the parent's flag and an unsampled request
still propagates `-00`.

`Trace::parse` / `Trace::to_header` / `Trace::of_request` are the propagation
codecs; `Span::start` / `Span::attribute` / `Span::finish` build manual child
spans for integrations; `SpanBuffer` is a bounded drop-new buffer with a
`dropped()` counter. `encode_otlp_traces` encodes
`resourceSpans`/`scopeSpans`/`spans` JSON and `export_spans` POSTs a batch to
the complete traces URL (`.../v1/traces`); metrics and traces share one
transport. `ExporterConfig.endpoint` remains the complete URL of one signal and
`max_points` is documented as metrics-only.

The span covers the middleware chain and the handler dispatch 之后 (after
dispatch): head parsing, routing, body reading, and the 400/408/413/417/431
early exits are pre-dispatch and outside the trace. Wrap tracing outside the
logger so `Trace::of_request` can see the server span; tracing never writes
`extensions["request-id"]`. `scripts/otlp_probe` and `scripts/load/otlp_check.py`
now exercise both signals, and a CI job runs the OTLP/HTTP round trip.

### Added — server-side sessions can be revoked and given a lifetime

`middleware` gains three public items; the `Cache` trait, the cache record
format, and both cookie formats are unchanged.

- **`revoke_session(cache, sid)`** deletes a session record, so the id stops
  resolving on the next request. It applies the same shape check the loader
  applies, so a malformed id is ignored rather than used as a cache key. The
  delete is best effort and inherits the cache's guarantees: an in-process LRU
  revokes only within its process, so a multi-process deployment needs a shared
  backend such as Redis.
- **`SESSION_ID_KEY`** (`"session-id"`) is set on the request extensions by
  `session_store` when the presented cookie carried a well-formed id that
  resolved to a live record. The signed `session` backend never sets it. The
  value is the id the request was loaded under, not the id a write creates, so
  it goes stale when the same request writes a new session. It is a
  bearer-equivalent credential: never log it, never serialize it.
- **`SessionStoreConfig::ttl(seconds)`** sets the server-side lifetime and
  returns `None` for zero or a negative value. `SessionStoreConfig::default()`
  is unchanged at 3600 seconds. The cookie's `Max-Age` is derived through the
  same check, so a public configuration can never emit `Max-Age <= 0` (which a
  browser reads as "delete now") alongside a cache record that never expires.

A logout is now the two public calls plus a clearing cookie:
`SESSION_ID_KEY` -> `revoke_session` -> a `Set-Cookie` with `Max-Age=0`.

### Changed — graceful shutdown

- Cancelling the task that runs `server.run`, `run_with`, `run_tls`,
  `run_tls_with_context`, or `run_h3` now closes the listening socket
  immediately, before the drain. New connections are refused instead of
  completing into a backlog that will never be served.
- HTTP/1.x: an accepted request (body read, `100 Continue`, dispatch, and the
  fixed-length response write) is shielded from the cancellation. A request
  whose head is read after the signal is dropped, and a streaming producer
  stops at its next await; its chunked body is left unterminated, so the
  client sees a truncated response rather than a complete one.
- HTTP/2: shutdown sends `GOAWAY(NO_ERROR)` whose `last_stream_id` is the
  highest stream actually dispatched (not the last HEADERS received), then
  drains the responses that were already dispatched.
- WebSocket: shutdown sends Close 1001 (going away); a normal handler return
  still sends Close 1000.
- `Config::shutdown_timeout_ms(ms)` and `SHANHAI_SHUTDOWN_TIMEOUT_MS` bound
  the drain. The default is 30 000 ms; `0` disables the deadline. When the
  deadline fires, the process exits with status 1.
- `run_h3` releases its UDP socket on every return path.

**Migration:** a process that embeds `run*` in another application (or a test
fixture) should set `shutdown_timeout_ms(0)`; otherwise a stuck drain exits
the whole process after 30 s. Streaming clients must treat a closed chunked
body as truncation, not completion.



### Added — one TLS certificate per virtual host

- `tls.Context::add_host(host, cert_path, key_path)` registers a certificate
  for one virtual host. A client that sends that name in the TLS server-name
  extension gets that certificate; every other name keeps the default one. The
  name is reduced to a host identity first, so `ALT.LOCALHOST` and
  `alt.localhost` are one host, a name that cannot be a host is refused, and a
  host that is already registered is refused as well.
- `TlsError::BadHost` separates a bad or duplicate host name from a broken
  certificate file. `TlsError` gained a variant, so an exhaustive `match` on
  it has to grow an arm.
- The match is exact — ASCII case folded, one trailing dot ignored, no
  wildcards. A wildcard certificate is the simpler answer: serve it as the
  default.

### Added — `server.run_tls_with_context`

- `server.run_tls_with_context(app, ctx, config~)` serves over TLS with a
  context the caller built. It is the one TLS serve body: `server.run_tls`
  builds a default context and delegates to it, so every TLS path has the
  same startup check, accept loop and cancellation behaviour. The context
  belongs to the caller and is not closed by the server.

### Changed — `HostGuard` compares host identities

- `HostGuard` used to compare the raw `Host` field, so it was case-sensitive
  and matched `example.com:8443` only by truncating at the first colon: every
  other spelling (`Example.COM:8443`, `example.com.`, `[::1]:8443`) failed to
  match, and a request to a host with a port was matched by truncating
  `host:port` blindly. The request host and the configured host are now both
  reduced to a host identity (`http.normalize_host`), so the case, the port and
  one trailing dot do not matter and an IPv6 literal keeps its brackets.
- **Migration:** a route that relied on the old exact match — or on the old
  truncation, which accepted `example.com:8443` for the guard `example.com`
  and also accepted `example.com:evil` for it — now matches only the
  identities. The `Host` field itself is unchanged, so `req.header("host")`
  still returns what the peer sent.

### Added — `web.Request::host`

- `Request::host()` returns the host identity of a request: ASCII lower case,
  without the port and without one trailing dot, with the brackets of an IPv6
  literal kept. It is `None` when the request names no usable host. A handler
  that serves several virtual hosts reads this instead of parsing the `Host`
  field.

### Fixed — the authority of a request wins over its `Host` field

- HTTP/2 and HTTP/3 kept the received `Host` field when it was present and
  dropped `:authority`, the other way round from HTTP/1.1, whose absolute-form
  target already overrode `Host`. RFC 9113 §8.3.1 says `:authority` names the
  target, so it now replaces the `Host` field instead of losing to it. The
  mapping is one function for both protocols, and HTTP/1.1 keeps its own
  priority: the authority of the request-target, then `Host`.

### Added — host identity in `http`

- `http.normalize_host(authority)` reduces a `Host` field or an absolute-form
  authority to one spelling: ASCII lower case, no port, at most one trailing
  dot removed, the brackets of an IPv6 literal kept. A value that is empty,
  carries whitespace or a control character, names a userinfo (`user@host`), or
  contains a `/` is not a host and yields `None`.
- `http.Request::host()` returns the host identity of a request, computed once
  when the request is built. It does not follow a later change to the header
  table.

### Fixed — the userinfo of an absolute-form target

- `http://user:secret@victim.example:8080/x` used to put the whole
  `user:secret@victim.example:8080` into the `Host` field. The userinfo is
  stripped before the authority is written, so the request names
  `victim.example:8080` and the secret does not travel past the request line.
### Added — `i18n`: language negotiation and message catalogs

`i18n/` adds request-scoped localization. `Catalog::new(default~, locales~)`
validates every tag and message table at startup and raises `I18nError`
(`InvalidLanguageTag`, `MissingDefault`, `DuplicateMessage`).
`Catalog::negotiate` orders `Accept-Language` by RFC 9110 weight, supports
`q=0` refusal and the `*` wildcard, and never answers 406: an empty, malformed,
or fully refused header yields the default locale. `Catalog::message` looks a
key up along the locale's truncation chain, then the default's, and returns
`None` for a missing key rather than the key itself.

`i18n.layer(catalog)` stores the negotiated locale in the request extensions
(`LOCALE_KEY`), appends `Vary: Accept-Language`, and appends
`Content-Language` for body-carrying responses. An outer layer or handler that
calls `set_locale` keeps precedence, and a locale chosen inside the handler is
what labels the response. `Catalog::locale_of` merges every
`Accept-Language` field instead of reading only the first.

`Catalog::message` is key-only by contract (X10): it takes `(locale, key)` and
returns the complete string. There is no `args` parameter, no interpolation,
and no `Map[String, Json]`; machine parameters stay in the validation 422
envelope. An application that needs server-side interpolation supplies its own
`(code, args, locale) -> String` translator.

The package carries no CLDR plural, date, or number rules — a plural is a key
choice (`item_one` / `item_other`). It has no file loader or embedded
resources: `Catalog::new` takes in-memory entries. Locale state lives only in
the request, never in a process-level global. `i18n` compiles on native and
wasm.
### Added — validation

A new pure leaf package `validation/` turns "which rule did this value break"
into a stable record and a versioned wire envelope, without adding a schema
DSL, an automatic execution hook, or an `HttpError` variant.

- `validation.Violation` is `path` (unescaped RFC 6901 tokens, `[]` for the
  root), `code` (an append-only ASCII token: `missing`, `length`, `range`,
  `one_of`, `pattern`, `cross_field`), and `args`
  (`Map[String, @json.Json]`).
- `validation.errors_to_json(errors, message?)` renders
  `{"schema_version":1,"errors":[{"path":"/age","code":"missing","args":{}}]}`.
  `path` is escaped as a JSON Pointer; `message` is an optional translator
  closure whose `None` leaves the envelope byte-for-byte neutral.
- Rules are plain functions; `Array::filter_map` already aggregates them in
  declaration order. A handler answers with
  `Response::json(errors_to_json(errors)).status(422)`.

Decoding is still two-stage and unchanged: a malformed body, or one whose
shape does not match a typed DTO, is the framework's single `400`; a decoded
value that breaks a rule is a `422` envelope. `web`'s runtime is unchanged; it
imports `validation` for its tests only.
### Added — guarded writes and `insert_get` on the PostgreSQL typed table

`PgTable::update_where` and `PgTable::delete_where` write through a
`@db.Predicate` and report how many rows changed, so a read-modify-write can
notice that it lost a race instead of overwriting the other writer. Both
refuse an empty predicate list. `PgTable::update` and `PgTable::delete` stay
as shorthands for a single primary-key predicate.

`PgTable::insert_get` returns the row the server made, through `RETURNING`.
This is the way to write a table whose key is not an integer: `PgTable::insert`
decodes the key with `as_int`, so a uuid key failed to decode there.
`PgTable::insert` is unchanged.

`PgTable::new` now refuses a qualified column name such as `users.id`: the
decoder reads a column by its bare name and `RETURNING` names a bare column,
so a qualified name could be written but never read back. The table name may
still be schema-qualified (`public.users`).

The `coverage` CI job now runs against a `postgres:16` service, the same one
the `db` job uses, so the live PostgreSQL paths are measured instead of
skipped.

### Added — guarded writes on the SQLite typed table

`Table::update_where` and `Table::delete_where` write through a `Predicate`
and report how many rows changed. The affected-row count is the answer an
optimistic lock asks: zero means another writer got there first, so a
read-modify-write can notice that it lost the race instead of overwriting the
other writer. Both refuse an empty predicate list, because an unguarded write
rewrites the whole table. `Table::update` and `Table::delete` stay as
shorthands for a single primary-key predicate, with the same behaviour as
before.

`Table::insert_get` returns the row the server made, through `RETURNING`, so
a server-generated key and every DEFAULT column come back without a second
query. Pass no values for a table whose columns are all generated. It needs
SQLite 3.35 or newer (2021); `libsqlite3` is loaded at run time, so an older
host reports the error when the statement runs. The `insert` path does not use
`RETURNING` and is unaffected.

### Changed — a typed table refuses a qualified column name

`Table::new` now rejects a column name such as `users.id`. The decoder reads a
column by its bare name and `RETURNING` names a bare column, so a qualified
name could be written but never read back. The table name may still be
schema-qualified (`public.users`). A caller that relied on the old, looser
check has to pass bare column names.

### Added — multi-column RETURNING and DEFAULT VALUES on INSERT

`Insert::returning_columns` returns several columns from the inserted row, so
a server-generated key, a default, and a timestamp come back in one round
trip instead of a follow-up SELECT. `Insert::returning` is the one-column
shorthand and behaves exactly as before.

`Insert::default_values` renders `INSERT INTO t DEFAULT VALUES`. A table whose
every column is generated by the server has no column list to insert, and
`Insert::to_sql` used to reject that shape outright, so the only way to write
such a row was raw SQL. `default_values` cannot be combined with `set` or
`row`; mixing them is a `DbError::Invalid`.

### Added — write-side predicates for UPDATE and DELETE

`db.Predicate` is a closed set of ten write-side operators: `Eq`, `Ne`, `Gt`,
`Ge`, `Lt`, `Le`, `Like`, `In`, `IsNull`, `IsNotNull`. `Update::where_pred` and
`Delete::where_pred` take one, and several on the same statement combine with
`AND`.

The write side used to have exactly one operator, `where_eq`, so a soft delete
(`deleted_at IS NULL`), a lease guard (`expires_at < ?`), and a
compare-and-set all had to fall back to hand-written SQL, losing the
identifier validation and parameter binding the builder provides. The read
side is unchanged: `Select` keeps its ten `where_*` builders, and a predicate
is not a second read vocabulary.

Values stay parameters and columns stay identifiers, so a predicate cannot
become SQL injection. `Predicate` is meant to be constructed and passed, not
matched on; match it with a wildcard branch, because a later version may add
variants.

### Added — the scripted transport is public

`server.ScriptedTransport` is now a public production type, not a private
helper inside a test file. `ScriptedTransport::new(input)` feeds one fixed byte
sequence, `written()` returns everything the driver wrote so far, and
`is_closed()` reports whether close propagated to the transport. A test can
therefore drive the real `serve_connection` loop in-process and assert on the
response bytes with no socket. The fields stay private, and the fake now
compiles in the same package as `Transport`, so a trait change can no longer
leave copies silently behind.

### Changed — unreachable route registrations fail at startup

`App::check()` now rejects a registration that an earlier registration without
guards provably covers. Every server entry point calls `check()` before binding
a port, so an app with such a registration no longer starts. The message names
the shadowed pattern and the earlier one:

    unreachable route registrations: GET /f/{x} is unreachable: /f/{p:*} (registered earlier, no guards) matches every request it would

The analysis is deliberately conservative. For static routes it requires the
same verb and canonical path. For dynamic routes it requires the same verb, the
same leading static prefix, and either a catch-all in the earlier pattern or
the same segment kinds. A guard on the earlier route makes it ineligible as a
shadower, so guarded-to-public fallbacks keep working; a guarded route can still
be reported when an earlier unguarded one covers it.

Fix an app that trips this by deleting the later registration, registering the
more specific route first, or adding a guard to the earlier one. The client
integration fixture registered `GET /echo-cookie` and `POST /echo` twice; the
duplicates are removed.

### Fixed — `SHANHAI_*` ranges are validated at startup

`Config::from_env` now rejects out-of-range values before any listener is
created: `SHANHAI_PORT` must be in `1..65535`, and
`SHANHAI_MAX_CONNECTIONS` and the three timeout variables must be `>= 1`. The
error is a `StartError` naming the variable and the constraint. A zero or
negative value used to abort the process in the semaphore or expire every
request immediately. Parsing rules, the `SHANHAI_REUSE_PORT` semantics, and the
malformed-value messages are unchanged.

### Fixed — coverage baseline recorded the real number

`scripts/ci/coverage-baseline.txt` listed `web 84.8`, but a clean checkout of
`befe6c5` measures 81.9, so the coverage gate failed before any change was
made. The baseline now records 81.9. Raising it back is a separate change that
must add tests. No code change.

### Fixed — documentation corrected against the code

No behavior change; the docs now say what the code does. Found by a
claim-by-claim audit of every README, `docs/`, skill, and package README.

- **Sessions.** The middleware table said `HMAC-SHA1`; the cookie is signed with
  HMAC-SHA256 and carries a server-checked expiry.
- **`wasm` target.** The docs advertised `wasm-gc`, but `moon.mod` declares
  `supported_targets = "+native+wasm"`, so a `--target wasm-gc` check is a
  no-op. The target is `wasm`; `ws` (zlib) and the server are native-only.
- **HTTP/2 dispatch.** `docs/PROTOCOL.md` and `http2/README.mbt.md` said streams
  were served one at a time; each stream is dispatched to its own task and the
  writes are serialized by a connection lock.
- **Handler shape.** Several docs wrote `async (Request) -> Response raise`;
  `Handler` is `async (Request) -> Response`, and a raising closure still
  satisfies it. `Service::call_or_error` is the single conversion point.
- **Streaming.** `docs/ARCHITECTURE.md` said the body was `Empty`/`Bytes` only;
  `Response::stream` and `Response::upgrade` ship.
- **`util`.** The package README listed `now_secs`/`monotonic_millis`, which do
  not exist; the clock API is `now_millis`/`now_amz`.
- **`docs/EXTRACTORS.md`.** A `handler2` adapter was described as "planned"; it
  is not planned, and `Request::param_typed` is the shipped substitute.
- **`CONVENTIONS.md`.** The limit list claimed a URL 8 KiB and a path 255-byte
  cap that the code does not have; the head limit is the only bound on a target.
- **`examples/hello`.** Its README claimed a 404 route; the example relies on the
  framework's automatic 404.
- **Test counts and example lists.** The translated READMEs still said 681
  tests; all three now say 787. `examples/demo-notes` is in the example table.
- **HTTP/3 verification.** The docs implied CI proves HTTP/3 with `aioquic`.
  The CI `h3` job installs no `libquiche`, and `h3_smoke.py` exits `0` when the
  library is unset, so a bare runner skips the path. The docs now say the check
  runs locally and on a runner that provides `libquiche`.
- **Point-in-time records.** `docs/AUDIT-2026-12-08.md` and
  `docs/REVIEW-2026-12.md` had "待修 / still open" statuses that the code has
  since fixed (C1–C3, H1–H13, 100-continue, multi-range, WebSocket close codes,
  chunked re-scan). Their status columns are re-checked and annotated; the
  original descriptions are kept as history.

### Added — `try_*` registration helpers and a dogfood example

- `App::try_get`/`try_post`/`try_put`/`try_delete`/`try_patch` and the same five
  on `RouteGroup` mirror `try_route`: register without a `catch` at the call
  site and let `App::check()` report a bad pattern at startup. Before this the
  deferred-error form required the full `try_route(@http.Method::Get, ...)`.
- `examples/demo-notes`: a session login, an HTML page, and a JSON API under a
  route group, built only from the public API. Its README records the three
  framework gaps that building it exposed.

### Added — route groups

- `App::group(prefix, layers~, guards~)` returns a `RouteGroup` whose
  `get/post/put/delete/patch/route/try_route` register under a shared prefix,
  with the group's middleware (inside app layers, outside the handler) and
  guards. `RouteGroup::group` nests, joining prefixes and stacking layers outer
  first; `RouteGroup::done` returns the app. Registering a prefix and its
  middleware used to require a global layer that inspected `req.path()`.
- Grouping is registration-time: `Route` gains a `layers` field and
  `Resolved::Found` carries it, so `resolve` costs the same as before and a
  route outside any group takes the old path exactly. A miss under a group
  prefix is still answered by the app-wide stack (documented limit).

### Fixed — h2c prior-knowledge HTTP/2

- The plaintext protocol sniffer compared only the first 14 bytes of the
  HTTP/2 client preface (`PRI * HTTP/2.0`) and handed that 14-byte prefix to
  the HTTP/2 state machine. The state machine waits for the full 24-byte
  preface, so `next()` kept returning "incomplete"; the driver saw buffered
  bytes, looped without reading the socket, and spun at 100% CPU. The sniffer
  now reads and compares the full preface and returns every byte it read.
- The HTTP/2 driver now only re-enters the parse loop when `next()` actually
  consumed bytes. A partial frame at the end of a read (the normal case when
  a frame spans TCP segments) previously caused the same no-progress spin.
  Pinned by a regression test that hands the driver a 14-byte prefix and
  requires it to read the rest.

### Added — `template`: context-aware escaping

- `Context` names the position an interpolated value lands in, and
  `Piece::ValueIn(Context, value)` escapes for it on render. The contexts are
  `Html` (the 1.x rule), `UnquotedAttribute`, `Url`, `JavaScript`, and `Css`;
  `escape(Context, value)` exposes the dispatch for callers that build strings
  by hand. `Piece::Value` still means `Html`, so existing templates render
  byte-identically.
- `escape_unquoted_attribute` neutralizes the characters that end an unquoted
  attribute (space, tab, LF, CR, FF, `=` and backtick), so
  `x onmouseover=alert(1)` stays one inert value.
- `escape_url` percent-encodes one URL component. `safe_url_href` additionally
  normalizes the way a browser does (`java\tscript:` becomes `javascript:`),
  refuses any scheme outside `http`, `https`, `mailto`, `tel`, `ftp`, `sms`
  (`is_safe_url_scheme`), refuses a raw `&` or control character in the scheme
  region (so `javascript&#58;` cannot hide the colon), and raises `InvalidUrl`,
  closing `javascript:` / `data:` `href` injection.
- `escape_js_string` escapes `& < > " ' /`, backslash, CR/LF, controls and
  U+2028/U+2029, so a value cannot close a `<script>` element or its string.
- `escape_css` escapes quotes, `url(…)` delimiters, angle brackets, `&`,
  newlines and controls as CSS hex escapes.
- Every hostile input is a byte-exact blackbox test; each was verified to fail
  with its escaper removed.

### Added — `sse`

- **`Stream::try_send` and `Stream::try_keep_alive` return `SendOutcome`**
  (`Sent` or `Disconnected`). The HTTP/1.x sinks raise when the transport write
  fails, and the driver's producer wrapper would swallow that error; the `try_`
  forms catch it and report it, so a handler can stop producing on a dead peer.
  `send` and `keep_alive` keep their 1.x `Unit` return, so existing handlers
  compile unchanged. On HTTP/2 and HTTP/3 the sinks swallow transport errors
  internally, so `Disconnected` is not yet observable there.
- **`sse.last_event_id(req)`** reads the `Last-Event-ID` request header a
  reconnecting `EventSource` sends, so a handler can resume after that id. An
  empty header counts as absent.

### Fixed — `sse` (WHATWG event-stream)

- **Negative `retry` is omitted.** `retry` accepts ASCII digits only, so a
  negative value is dropped at encode time rather than emitted for the client
  to ignore. `retry: 0` is still valid.
- Encoding is now pinned by byte-exact tests: comment-only events, empty data
  (`data: \n\n`), a payload ending in `\n` (final empty line preserved),
  multi-line and CR/CRLF data, `retry`, a full stream assembled from several
  events, and one ordered chunk per `send`. No encoding behavior changed for
  these cases; the tests lock the existing wire format.

### Added — client TLS trust and stricter URL/redirect handling

- **`client` TLS trust.** `Client::tls_no_verify()` and
  `Client::tls_root(pem_file)` select `@tls.NoVerification` or a private PEM
  root; `SystemRoot` stays the default, so disabling verification is always an
  explicit opt-in. Before this the client could only verify against the system
  root.
- **`client` URL parsing.** A URL userinfo component (`user:pass@`) is dropped
  instead of becoming part of `Host`, an empty host is rejected instead of
  connecting to the local default port, and a fragment is stripped from the
  request target rather than sent on the wire.
- **`client` relative redirects.** Resolve a `Location` per RFC 3986 §5.2:
  query-only (`?q`), network-path (`//host/p`), `..`/`.` segments, and an
  absolute path are all handled. A `..` reference no longer reaches the server
  unresolved.
- **`client` secure cookies.** A `Set-Cookie` with `Secure` is withheld from an
  `http` request, so a redirect that downgrades the scheme cannot leak it
  (RFC 6265 §8.6).
- **`client` cross-origin redirects.** `Authorization`, `Cookie`, and
  `Proxy-Authorization` are stripped when a redirect changes scheme, host, or
  port (RFC 9110 §15.4). Before this the headers followed the redirect to any
  host.

### Fixed — protocol conformance gaps

A standards pass over the wire codecs and drivers closed the following gaps,
each pinned by a byte-level test.

- **HTTP/1.x field values.** Reject every control character except HTAB
  (RFC 9110 §5.5) instead of only CR/LF/NUL, and strip the whole OWS run around
  a value rather than a single space, so a tab or extra space no longer leaks
  into a token a handler compares exactly.
- **`Date` header.** Every response now carries one (RFC 9110 §6.6.1) unless a
  handler supplied its own.
- **Bodyless statuses.** 1xx/204/304 no longer put body bytes, `Content-Length`,
  `Transfer-Encoding`, or a running stream producer on the wire
  (§8.6, §15.3.5, §15.4.5). The rule lives once in `Response::wire_body` and is
  shared by the HTTP/1.x and HTTP/2 drivers.
- **Host requirement.** An HTTP/1.1 request with an origin-form target and zero,
  duplicate, or empty `Host` fields is a 400 (RFC 9112 §3.2); absolute-form and
  HTTP/1.0 are exempt.
- **413 for cap overflow.** A body over the route cap — fixed-length or chunked
  — is answered 413, not a generic 400 (RFC 9110 §15.5.4), and the cap reaches
  the chunked decoder so a chunked body cannot buffer past it.
- **HTTP/2 connection-specific fields.** `Connection`, `Keep-Alive`,
  `Transfer-Encoding`, and `Upgrade` are dropped from responses (RFC 9113
  §8.2.2), where they are a connection error.
- **WebSocket.** Text messages are validated as UTF-8 after reassembly and fail
  the connection with 1007 on invalid input (RFC 6455 §5.6). A received Close
  frame is validated (§5.5.1, §7.1.6): a one-byte payload, a reserved code
  (1005/1006/1015), or a non-UTF-8 reason answers 1002.
- **Range requests.** At most 16 ranges and at most 4x the file size in total
  (RFC 9110 §14.2); a request over either cap falls back to the full 200
  resource, so repeated `0-` ranges cannot amplify into many full-file reads.
- **Cookies.** `SameSite=None` now always emits `Secure` (RFC 6265bis), which a
  browser otherwise uses to drop the cookie silently.
- **SSE.** `data:` splits on CRLF/LF/CR and single-line fields fold embedded
  line breaks, so a value cannot inject a field (WHATWG event-stream).

### Security and correctness — post-1.0 hardening

- **Routing.** The router matches on a canonical request path: each segment is
  percent-decoded once (unreserved only, `%2F` stays encoded), an invalid escape
  or NUL/control byte is a 400, and static literals are canonicalized at compile
  time. A request for `/users/%6De` now reaches the static `/users/me` route
  instead of the `{id}` route, so a guard on the static route cannot be
  side-stepped by encoding. A 404/405 is found through the route indexes rather
  than a full table scan, keeping long-path probes cheap.

- **Session cookies (breaking).** Cookies now carry `iat`/`exp` inside an
  HMAC-SHA256 signature (`iat.exp.payload.sig`), so expiry is enforced on the
  server and the previous `payload.sig` format is rejected. Existing sessions
  must re-authenticate. Server-side session ids are rotated on write and
  client-supplied ids the server did not issue are rejected (fixation).
- **CORS.** A wildcard `origins` with credentials no longer reflects an
  arbitrary `Origin`; the credentialed wildcard response carries no
  `Access-Control-Allow-Origin`.
- **Static files.** Symlink escapes are blocked with `realpath` containment;
  `If-None-Match`/`If-Modified-Since`/`If-Range` follow RFC 9110.
- **Compression.** 206 responses, `no-transform`, and already-encoded bodies
  are not recompressed; exactly one `Content-Length` is emitted and
  `Set-Cookie` survives gzip.
- **Chunked bodies.** Decoding keeps progress across reads (no livelock on a
  body larger than one read), an oversized chunk size is rejected before
  buffering, and the remaining route cap shrinks per chunk.
- **WebSocket.** Frames coalesced into one read are retained across `recv`
  calls instead of being dropped (RFC 6455 §5).
- **PostgreSQL.** Extended-protocol parameter binding, typed rows, bounded
  async pool, transactions with savepoints, TLS via `SSLRequest`, bounded
  backend message sizes, and `statement_timeout`.
- **Database.** SQLite/MySQL adapter error and statement lifecycle fixes,
  duplicate row columns, migration checksums, and strict real conversion.

## 1.0.0 — 2026-12-08

The first stable release. It carries the HTTP/1.1 core and framework layer (the
original 0.1.0 scope) plus HTTP/2, HTTP/3 over QUIC, an HTTP client, WebSocket
compression, PostgreSQL/MySQL/SQLite drivers, Redis, S3 storage, OpenTelemetry,
and password hashing.

### HTTP/2 (Phase 5c, 5d)

- New `http2` package: HPACK (static + dynamic table + Huffman, verified against
  RFC 7541 Appendix C vectors and a hyper-h2 header block), frame codecs, a
  per-connection state machine with stream state and flow control, and
  response framing. The encoder never indexes, so it cannot desync a client's
  dynamic table.
- `server`: HTTP/2 over TLS via ALPN (`Context::enable_h2`, `Config::http2`) and
  cleartext prior knowledge by sniffing the `PRI * HTTP/2.0` preface, so one
  port serves HTTP/1.x and HTTP/2. `server/h2.mbt` bridges the state machine to
  `App`.
- `server/tls`: `Context::enable_h2` and `Conn::alpn_selected`; the ALPN offer
  list is a static constant, so no `libcrypto` dependency.
- Verified end to end with `curl --http2` (TLS) and hyper-h2 (h2c) in
  `scripts/load/http2.sh`, run as a CI job.

### Fixed

- `TcpTransport::read_some` silently dropped bytes beyond `max_len` when the
  socket delivered a larger chunk. Protocol sniffing (and any bounded read)
  could therefore lose the bytes that followed. It now keeps them and returns
  them on the next read.
- `SETTINGS_MAX_FRAME_SIZE` advertised 16383, which RFC 9113 §6.5.2 defines as
  below the minimum; the default is 16384.

### Typed rows, streaming multipart, migrations (Phase 2e, 3e, 6b, 6c, 6h)

- `web`: `Request::param_typed[T]` via a `FromParam` trait (String/Int64/Int32/
  Bool); a bad or missing path segment is a 400.
- `web`: `MultipartReader` streams parts from a `Payload`, buffering one part at
  a time; the boundary can straddle reads.
- `db`: typed row decoding with `RowDecoder`, `Statement::all_typed`/
  `one_typed`, and `row_int`/`row_text`/`row_double`.
- `db.migrate`: ordered, idempotent SQL migrations, one transaction per step,
  recorded in `schema_migrations`.
- `redis`: `Pool`, a bounded pool that fails fast and discards a connection that
  errored mid-command.
- HTTP/1.0 verified: no `Host` required, no chunked framing to a 1.0 peer.

### OpenTelemetry and HTTP/2 concurrency (Phase 4f)

- `observe`: OTLP/HTTP JSON export (`encode_otlp`, `export_metrics`) for
  counters, gauges, and histograms, with 64-bit fields as strings and a
  `service.name` resource. Validated against an HTTP collector stub.
- `server/h2`: each HTTP/2 stream now dispatches to its own task, so a slow
  handler does not delay another stream's response; frame writes are serialized
  under a connection mutex. Verified by `scripts/load/h2_concurrency.py`.

### HTTP client (Phase 5g)

- New `client` package: `Url::parse`, `Request`/`Response`, and a `Client` with
  connection pooling keyed by origin, redirect following (301/302/303/307/308
  with method rewriting per RFC 9110), and a per-host cookie jar. A connection
  that failed before a response is retried once on a fresh one.

### Fixed

- `Set-Cookie` and `Transfer-Encoding: chunked` were appended after the head's
  terminating blank line, so they landed in the **body** of every response that
  used them. The driver now passes them to `http.Response::write_head_with`,
  which writes them before the blank line. Pinned by `server/verb_test.mbt` and
  `server/stream_test.mbt`.

### HTTP/3 over QUIC (Phase 5e)

- New `quic` package: a libquiche binding resolved with `dlopen` (config, accept,
  feed, send, HTTP/3 events) plus a self-contained UDP socket, because the
  stdlib UDP server exposes receive but not `sendto`. ALPN `h3`, QUIC v1.
- `server/h3.mbt`: the HTTP/3 server loop. Datagrams are routed to connections
  by connection id (long headers by the client's DCID, short headers by the
  server's), the H3 layer is created on handshake completion, and request events
  map to the same `App` as HTTP/1.x and HTTP/2.
- Verified end to end with `aioquic`: a plain and a JSON response over QUIC
  (`scripts/load/h3_smoke.py`, skipped when libquiche is absent).

### WebSocket permessage-deflate (Phase 5f)

- `util/deflate`: raw DEFLATE (RFC 1951) via zlib resolved with `dlopen`, with a
  caller-supplied output cap so a decompression bomb is refused.
- `ws`: `permessage-deflate` negotiation, RSV1 handling, per-message
  compression/decompression, `Conn::send_text_compressed`, and `ws.accept` which
  builds the 101 response and runs a connection loop.
- `web.Response::upgrade` / `server`: a handler can take over the connection
  after the head, which is what a WebSocket needs.
- `ws`: the frame decoder no longer rejects RSV1 outright (it is legal when the
  extension is negotiated) and `Conn::recv` now applies the **client** masking
  rule (a server receives masked frames), which the old tests had inverted.
- New `examples/websocket` echo server; verified against Python's `websockets`
  library with compression on and off.

### Object storage (Phase 8d, 8e, 8f)

- `S3` multipart upload: `create_multipart`, `MultipartUpload::upload_part`,
  `complete`, `abort`. Parts are concatenated by number regardless of upload
  order; ETags are carried verbatim. Verified against MinIO, including the 5 MiB
  minimum-part rule and out-of-order parts.
- Presigned URLs: `S3::presign_get` and `S3::presign_put` sign the query string
  so a browser uploads or downloads without the secret key. Verified against
  MinIO with no `Authorization` header.
- `impl Storage for S3`, including `list` via `ListObjectsV2`, so a handler
  written against `&Storage` works with a local directory or an object store
  unchanged. `examples/storage` shows the route-factory wiring.
- `server/sniff.mbt`: the h2c detector no longer duplicates the bytes it already
  accepted when a read crosses the preface boundary (any HTTP/1.x request whose
  first read exceeded 14 bytes was corrupted).
- `server`: a stray second CRLF separated the response head from the body,
  prepending two bytes to every body while `Content-Length` stayed correct. A
  body whose Content-Length is honoured lost its last two bytes client-side.
  Pinned byte-exactly by `server/verb_test.mbt`.

### PostgreSQL (Phase 6e, 6f)

- New `db/postgres`: the frontend/backend protocol v3 in MoonBit. Startup,
  cleartext/MD5/SCRAM-SHA-256 authentication, simple query, text values with
  NULL, `CommandComplete` row counts, and SQLSTATE-carrying `Server` errors.
- SCRAM and MD5 are pinned to values from an independent implementation in
  `auth_test.mbt`; the whole path is verified end to end against a live
  PostgreSQL 16 in `live_test.mbt` (skips without a server, fails on a protocol
  error).
- `util`: MD5 (RFC 1321 vectors), required by PostgreSQL's legacy auth and
  MySQL's `mysql_native_password`.

### Password hashing (Phase 7e)

- `util`: PBKDF2-HMAC-SHA256 (RFC 8018 vectors), scrypt (RFC 7914 vectors), and
  `hash_password` / `verify_password` / `needs_rehash` over a self-describing
  `$scrypt$n=…,r=…,p=…$salt$hash` format. Verification is constant-time; a
  malformed stored hash raises instead of reporting a failed login.

### DoS resistance (Phase 0i)

- `scripts/load/smoke.py` + `scripts/load/run.sh`: launches the real server,
  then opens 50 trickling half-heads, 10 stalled bodies, and 50 idle
  connections. Asserts that a healthy request is still answered `200 OK` in
  milliseconds, that each stalled request receives `408`, and that idle
  connections are closed without a response. Runs as the `dos` CI job.
- `examples/hello` now reads its listen address and timeouts from the
  environment (`Config::from_env`), so the smoke test can point it at a free
  port.

### `http`

- `Expect` header parsing; `100 Continue` is answered before the body is read.
- Absolute-form and asterisk-form request targets resolve to the right path.
- `multipart/byteranges` for a multi-range static request.
- `Cookie` / `Set-Cookie` codec: request-header parsing, attribute parsing, and
  serialization. Sessions use it instead of hand-built strings.
- `Form::parse` for `application/x-www-form-urlencoded`.
- Multipart `parse` for buffered `multipart/form-data`, with part count,
  per-part byte, and total byte limits.

### `web`

- `Request::form` and `Request::multipart` (415 on the wrong content type, 413
  over a limit).
- `App::routes()` and `App::route_count()` for introspection.

### `web`

- `Payload` (`req.body_stream()`): incremental body reader with a caller-owned
  limit. Routes opt in with `streaming=true`; the driver then hands the payload
  instead of buffering.
- `App::lookup` and `Resolved::is_streaming` split route resolution from
  dispatch so the driver can decide before reading the body.

### `middleware`

- `LoggerConfig::json()` for one JSON object per request.

### `observe`

- Latency histograms with fixed 1 ms–5 s buckets, rendered as Prometheus
  `_bucket`/`_sum`/`_count`. The metrics middleware records
  `shanhai_request_duration_ms`.

### `server`

- `Config::from_env` reads `SHANHAI_HOST`, `SHANHAI_PORT`,
  `SHANHAI_MAX_CONNECTIONS`, the three timeouts, and `SHANHAI_REUSE_PORT`.
- `Config::reuse_port` enables `SO_REUSEPORT` for process-per-port workers.
- `Connection::stream_body` exposes the connection as a `Payload`.
- Idle keep-alive timeout (`Config::idle_timeout_ms`); an idle connection is
  closed quietly, a stalled request still gets 408.
- Graceful shutdown: in-flight requests are shielded from cancellation.
- `Connection::read_head` now propagates parse errors instead of swallowing
  them (a malformed head was producing an empty reply).
- `with_timeout` replaces `with_timeout_opt` so a deadline and a bad request
  stay distinguishable.

### Fixed

- A non-empty response body was never written to the wire: the write path used
  `is Body::Bytes(b)`, and `is` does not bind its pattern variable. It is a
  `match` now.
- `App::handle` rebuilt the request when attaching route params, dropping the
  streamed payload and the extensions middleware had populated.
- Response splitting: outbound header names and values are validated; a CRLF in
  either is dropped, not written.
- Duplicate `Content-Length` with differing values is rejected (CL.CL desync).
- A transfer-coding list other than a lone `chunked` is rejected instead of
  mis-decoded.
- HEAD falls back to a GET route; an explicit HEAD route wins.
- OPTIONS is answered automatically and runs through middleware.
- A bodyless status (1xx, 204) no longer carries `Content-Length: 0`.
- HTTPS to an HTTP/1.0 peer close-delimits instead of emitting chunked framing.
- Chunk sizes above `Int32` and WebSocket 64-bit lengths with the MSB set are
  rejected instead of truncating.
- WebSocket reassembled messages are capped; a stray `Continuation` is rejected.
- Static `Range` requests seek instead of reading the whole file.

### Initial stack (HTTP/1.1 core)

A complete HTTP/1.1 stack, a framework layer, and the batteries a service needs
to run behind TLS.

### `http`

- Methods, statuses with canonical reason phrases, versions.
- Case-insensitive, order-preserving header map with duplicate support.
- Request-head parser with configurable head/field/line limits.
- Body framing (length, chunked, close-delimited) with smuggling-ambiguous
  framing rejected.
- Chunked encode/decode.
- HTTP-date parse (IMF-fixdate, RFC 850, asctime) and format.
- Percent decoding, query parsing, and path/query encoding.

### `router`

- Pattern compiler: static, `{name}`, `{name:*}`.
- Route table precedence: static first, then longest static prefix, then
  registration order.

### `util`

- Clock, crypto-strength random bytes and tokens.
- SHA-1 and HMAC-SHA1 with constant-time comparison.
- ASCII case folding.
- Request-scoped string extensions.

### `web`

- `App`, `Route`, `Service`, middleware `Layer`, `HttpError`, `Response`.
- Extractors: path params, query, JSON, raw body, headers.
- Guard trait with `MethodGuard`, `HeaderGuard`, `HostGuard`, and
  `Any`/`All`/`Not` combinators.

### `server`

- Async TCP accept loop with keep-alive and pipelining.
- Connection driver with head/body limits and 400/431/413 responses.

### `server/tls`

- A self-contained OpenSSL binding driven by memory BIOs, resolved with
  `dlopen` at first use.
- `run_tls` for HTTPS; verified end to end against `curl` over TLS 1.3.

### `files`

- Static serving with ranges, ETags, `Last-Modified`, directory index files and
  listings, MIME lookup, and traversal protection.

### `ws`

- RFC 6455 frame codec, handshake validation and accept-key computation,
  fragmented-message assembly, ping/pong, and close.

### `sse`

- Event framing and a streaming writer.

### `middleware`

- Access logging, CORS, gzip negotiation, signed-cookie sessions.

### `observe`

- Metrics registry with Prometheus text rendering and a metrics middleware.

### `db`

- `db.Pool`: a bounded connection pool; `run` lends a connection and returns it.
- `db/mysql`: a MySQL/MariaDB driver over `dlopen`'d `libmariadb`, using the
  text protocol with mandatory escaping.

### `middleware`

- `session_store`: server-side sessions over any `cache.Cache`; the cookie
  carries only an opaque id.
- `security_headers`: CSP, HSTS, `X-Content-Type-Options`, `X-Frame-Options`,
  `Referrer-Policy`, `Permissions-Policy`, with strict defaults.
- `csrf`: double-submit tokens in a header, safe methods exempt.
- `bearer`: bearer-token authentication into the request extensions.

### `web` / `server`

- `body_limit=` at route registration; the driver rejects an oversized body
  before reading it. The cap bounds fixed-length, chunked, and streamed bodies
  alike, and an oversized declared length is refused before `100 Continue`.

### `template`

- Escape-by-default HTML rendering; `Trusted` is the explicit unsafe path.

### `storage`

- `Storage` trait with a local-filesystem backend (traversal-rejected keys).
- `S3` client: SigV4 signing, put/get/delete, path-style (MinIO) and
  virtual-hosted addressing. Verified end to end against MinIO.

### `util`

- SHA-256 and HMAC-SHA256 (SigV4), and `now_amz` for the `YYYYMMDDTHHMMSSZ`
  timestamp SigV4 signs.

### `redis`

- RESP2 encode/decode in pure MoonBit, a connection over the async socket, and
  typed commands for strings, keys, hashes, `SET NX PX`, and `PING`.

### `cache`

- `Cache` trait with a bounded LRU backend and a Redis backend; `get_or_load`
  runs the loader only on a miss. Redis keys carry a schema-version prefix.

### `db`

- SQLite driver: `dlopen`-based binding (no headers, no `-lsqlite3`), prepared
  statements, one portable `Value` type, and `transaction` with `errdefer`
  rollback.
- PostgreSQL, MySQL/MariaDB, and Redis are designed in `docs/DATABASE.md` and
  planned as roadmap Phase 6.

### Examples

- `examples/hello`, `examples/https`, `examples/middleware`.
