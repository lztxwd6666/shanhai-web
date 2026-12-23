///|
/// Server configuration.
pub struct Config {
  host : String
  port : Int32
  /// Maximum simultaneous connections.
  max_connections : Int32
  /// Per-request head limits.
  limits : @http.Limits
  /// Socket backlog behaviours.
  reuse_addr : Bool
  /// Deadline for reading a complete request head, in milliseconds. A peer that
  /// trickles one byte at a time is the classic slowloris; without this the
  /// connection occupies a slot forever.
  head_timeout_ms : Int32
  /// Deadline for reading the request body, in milliseconds.
  body_timeout_ms : Int32
  /// How long an idle keep-alive connection may wait for the next request.
  idle_timeout_ms : Int32
  /// Enable `SO_REUSEPORT` so several processes can bind the same port.
  ///
  /// MoonBit's async runtime is single-threaded and cooperative: one process
  /// uses one core. Running N processes with this flag is the supported way to
  /// use N cores, and it needs no shared state because the kernel distributes
  /// connections. Do not also set this in a process that expects to be the only
  /// listener.
  reuse_port : Bool
  /// Negotiate HTTP/2 over TLS with ALPN. A client that offers `h2` gets the
  /// HTTP/2 driver; every other client gets HTTP/1.x on the same port.
  http2 : Bool
  /// Hard deadline for a graceful drain, in milliseconds.
  ///
  /// After a shutdown cancellation the listener closes immediately and the
  /// accepted work drains. If that work has not finished by this deadline the
  /// process exits with status 1, so a handler that ignores cancellation can
  /// never keep the process alive. `0` disables the deadline: useful for an
  /// in-process embedding (tests, a server inside another application) where
  /// exiting the whole process would be wrong.
  shutdown_timeout_ms : Int32
  /// Optional observer for every completed request/response, including
  /// pre-dispatch early responses. `None` keeps observation disabled.
  request_observer : @web.RequestObserver?
  priv response_write_observer : ((@web.WireProtocol, Int32, String?) -> Unit raise)?
}

///|
pub fn Config::new(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
) -> Config {
  {
    host,
    port,
    max_connections: 1024,
    limits: @http.default_limits,
    reuse_addr: true,
    head_timeout_ms: 10_000,
    body_timeout_ms: 30_000,
    idle_timeout_ms: 15_000,
    reuse_port: false,
    http2: true,
    shutdown_timeout_ms: 30_000,
    request_observer: None,
    response_write_observer: None,
  }
}

///|
pub fn Config::max_connections(self : Config, n : Int32) -> Config {
  { ..self, max_connections: n, }
}

///|
pub fn Config::head_timeout_ms(self : Config, ms : Int32) -> Config {
  { ..self, head_timeout_ms: ms, }
}

///|
pub fn Config::body_timeout_ms(self : Config, ms : Int32) -> Config {
  { ..self, body_timeout_ms: ms, }
}

///|
pub fn Config::idle_timeout_ms(self : Config, ms : Int32) -> Config {
  { ..self, idle_timeout_ms: ms, }
}

///|
/// Let several processes share the listening port (`SO_REUSEPORT`).
pub fn Config::reuse_port(self : Config, enabled : Bool) -> Config {
  { ..self, reuse_port: enabled, }
}

///|
/// Enable or disable HTTP/2 over TLS. Enabled by default.
pub fn Config::http2(self : Config, enabled : Bool) -> Config {
  { ..self, http2: enabled, }
}

///|
/// Set the hard deadline for a graceful drain, in milliseconds.
///
/// A non-positive value disables the deadline, which is the right choice for an
/// in-process embedding that must not let a stuck drain exit the process.
pub fn Config::shutdown_timeout_ms(self : Config, ms : Int32) -> Config {
  { ..self, shutdown_timeout_ms: ms, }
}

///|
/// Install the request-outcome observer.
///
/// The observer runs once per completed request/response, after the response
/// has been written, including pre-dispatch early responses (400/408/413/417/
/// 431), framework 404/405/OPTIONS responses, and streaming responses after
/// their producer finishes. A response that upgrades the connection is
/// reported once when its head is written; takeover bytes are not events.
/// Observer raises are swallowed, and a slow callback delays only the
/// connection loop after the response is already on the wire.
pub fn Config::request_observer(
  self : Config,
  observer : @web.RequestObserver,
) -> Config {
  { ..self, request_observer: Some(observer), }
}

///|
/// Observe confirmed local writes of dispatched final responses. Callback
/// arguments are the wire protocol, actual status and matched route pattern.
/// The event is not peer delivery or acknowledgment. This is independent of
/// request_observer; early request rejections are not included here.
pub fn Config::response_write_observer(
  self : Config,
  observer : (@web.WireProtocol, Int32, String?) -> Unit raise,
) -> Config {
  { ..self, response_write_observer: Some(observer), }
}

///|
pub fn Config::limits(self : Config, limits : @http.Limits) -> Config {
  { ..self, limits, }
}

///|
/// Serve `app` on a plaintext TCP listener until cancelled.
pub async fn run(app : @web.App, config~ : Config) -> Unit {
  run_with(app, config~) catch {
    StartError(msg) => raise Failure(msg)
  }
}

///|
/// The connection loop: accept, then drive HTTP requests until the peer closes
/// or a protocol error forces a close.
pub async fn serve_forever(
  app : @web.App,
  server : @socket.TcpServer,
  config : Config,
) -> Unit {
  serve_plain_with_app(_ => app, server, config)
}

///|
/// Serve an existing plaintext TCP listener using host-specific apps.
/// HTTP/1.x and HTTP/2 prior knowledge select the app per request or stream.
/// The caller owns binding and route configuration, as with serve_forever;
/// this does not configure TLS, ALPN, SNI, or HTTP/3.
pub async fn serve_host_forever(
  router : @web.HostRouter,
  server : @socket.TcpServer,
  config : Config,
) -> Unit {
  serve_plain_with_app(req => router.app_for(req), server, config)
}

///|
async fn serve_plain_with_app(
  select_app : (@web.Request) -> @web.App,
  server : @socket.TcpServer,
  config : Config,
) -> Unit {
  serve_connections(server, config, tcp => {
    // The connection closes when its handler ends, including on cancellation
    // unwind. `serve_connections` never closes a connection socket itself.
    let wrapper = TcpTransport::new(tcp)
    let transport : &Transport = wrapper
    defer Transport::close(wrapper)
    serve_plain_transport(select_app, transport, config)
  })
}

///|
async fn serve_plain_transport(
  select_app : (@web.Request) -> @web.App,
  transport : &Transport,
  config : Config,
) -> Unit {
  // A plaintext connection may be HTTP/1.x or HTTP/2 with prior knowledge.
  // The two are distinguishable by the first bytes on the wire: the HTTP/2
  // preface starts with `PRI * HTTP/2.0`, which is not a valid HTTP/1.x
  // request line. Detecting it here means one port serves both, with no
  // separate h2c entry point to configure.
  let start = @async.now()
  let (is_h2, prefix) = @async.with_timeout(
    config.head_timeout_ms,
    async fn() { sniff_h2(transport) },
    error=TimeoutSentinel,
  ) catch {
    // A protocol has not been selected yet. Close quietly rather than
    // writing HTTP/1 bytes to an unknown peer.
    _ => return
  }
  if prefix.length() == 0 {
    return
  }
  if is_h2 {
    serve_h2_with_app(
      select_app,
      transport,
      prefix,
      idle_timeout_ms=config.idle_timeout_ms,
      request_observer?=config.request_observer,
      response_write_observer?=config.response_write_observer,
    ) catch {
      _ => ()
    }
  } else {
    // The first head has one deadline, not a fresh allowance after
    // protocol detection. All later requests use the idle deadline.
    let elapsed = @async.now() - start
    guard elapsed < config.head_timeout_ms.to_int64() else { return }
    let remaining = if elapsed > 0L {
      config.head_timeout_ms - elapsed.to_int()
    } else {
      config.head_timeout_ms
    }
    let conn = Connection::with_prefix(transport, prefix)
    serve_connection_with_app(select_app, conn, {
      ..config,
      head_timeout_ms: remaining,
    }) catch {
      _ => ()
    }
  }
}

///|
/// A plaintext transport wrapper. A struct (rather than implementing `Transport`
/// directly on `Tcp`) keeps the trait coherent for TLS, which wraps a different
/// underlying connection.
///
/// It holds a pushback buffer because `read_some` may hand back fewer bytes than
/// the socket delivered: a caller that asks for 14 bytes must not cause the rest
/// of the TCP segment to be dropped. The excess is kept and returned on the next
/// read. Without this, protocol sniffing silently discards the bytes that follow
/// the detected prefix.
pub struct TcpTransport {
  tcp : @socket.Tcp
  mut pending : Bytes
}

///|
/// Build a transport over a connected socket.
pub fn TcpTransport::new(tcp : @socket.Tcp) -> TcpTransport {
  { tcp, pending: b"", }
}

///|
pub impl Transport for TcpTransport with fn read_some(self, max_len~) {
  if self.pending.length() > 0 {
    if self.pending.length() <= max_len {
      let all = self.pending
      self.pending = b""
      return Some(all)
    }
    let out = self.pending[:max_len].to_owned()
    self.pending = self.pending[max_len:].to_owned()
    return Some(out)
  }
  match @socket.Tcp::read(self.tcp) {
    None => None
    Some(data) =>
      if data.length() > max_len {
        self.pending = data[max_len:].to_owned()
        Some(data[:max_len].to_owned())
      } else {
        Some(data)
      }
  }
}

///|
pub impl Transport for TcpTransport with fn write_all(self, data) {
  @socket.Tcp::write(self.tcp, data)
}

///|
pub impl Transport for TcpTransport with fn close(self) {
  @socket.Tcp::close(self.tcp)
}

///|
pub impl Transport for TcpTransport with fn peer_addr(self) {
  Some(@socket.Tcp::remote_addr(self.tcp).to_string())
}

///|
/// What happened to one accepted request.
priv enum ServeStep {
  /// The response is on the wire; the connection may serve another request.
  Written
  /// Body writes completed; connection teardown delimits an HTTP/1.0 stream.
  CloseDelimited
  /// The exchange failed or the connection has been handed off.
  Abandoned
}

///|
/// Write a dispatched response and report whether the connection may continue.
///
/// This runs outside the request shield: a streaming producer must be able to
/// observe a shutdown (the fixed-length write protects itself inside
/// `write_response`, so an accepted response is still not truncated).
async fn write_step(
  conn : Connection,
  response : @web.Response,
  version : @http.Version,
  verb : @http.Method,
  on_takeover_head? : () -> Unit,
  track_close_delimited~ : Bool = false,
) -> ServeStep {
  conn.write_for_driver(
    response,
    version,
    verb,
    on_takeover_head?,
    track_close_delimited~,
  ) catch {
    _ => ServeStep::Abandoned
  }
}

///|
/// Resolve write metadata only for an installed observer.
async fn write_observed_h1(
  conn : Connection,
  response : @web.Response,
  version : @http.Version,
  verb : @http.Method,
  status : Int32,
  route_pattern : String?,
  observer : (@web.WireProtocol, Int32, String?) -> Unit raise,
) -> ServeStep {
  let wire : @web.WireProtocol = if version is @http.Http10 {
    Http10
  } else {
    Http11
  }
  // Match the HTTP/1 serializer's status normalization.
  let actual_status = if status >= 100 && status <= 999 { status } else { 500 }
  let observer = Some(observer)
  let on_takeover_head = if response.take_upgrade() is Some(_) {
    Some(() => {
      notify_response_write(
        observer,
        wire,
        Confirmed,
        actual_status,
        route_pattern,
      )
    })
  } else {
    None
  }
  let step = write_step(
    conn,
    response,
    version,
    verb,
    on_takeover_head?,
    track_close_delimited=true,
  )
  if actual_status >= 200 && (step is Written || step is CloseDelimited) {
    notify_response_write(
      observer,
      wire,
      Confirmed,
      actual_status,
      route_pattern,
    )
  }
  step
}

///|
/// The shielded part of one request: read the body, answer `100 Continue`, and
/// dispatch. The head has already been read, so from here to the handler return
/// is one unit of accepted work; a shutdown cancellation must not tear it in
/// half.
///
/// Returns the response to write, or `None` when the request was answered
/// before reaching the handler (a 400/408/413/417 written here).
priv enum DispatchOutcome {
  Early(@web.RequestOutcomeKind, Int32)
  Done(@web.Response)
  Dropped
}

///|
/// The shielded part of one request: read the body, answer `100 Continue`, and
/// dispatch. The head has already been read, so from here to the handler return
/// is one unit of accepted work; a shutdown cancellation must not tear it in
/// half.
///
/// Returns the dispatched response or an early outcome already written to the
/// connection, together with the matched route pattern for the observer.
async fn dispatch_request(
  select_app : (@web.Request) -> @web.App,
  conn : Connection,
  config : Config,
  request : @http.Request,
  version : @http.Version,
  verb : @http.Method,
) -> (DispatchOutcome, String?) {
  // Decide the route *before* touching the body: a streaming route gets the
  // connection, a buffered route gets the bytes. Reading first would defeat
  // the point of streaming.
  let probe = @web.Request::new(request, [])
  // Attach transport context before a guard can inspect it. Never take the
  // socket address from client-provided forwarding headers.
  if conn.peer_addr() is Some(peer) {
    probe.extensions().set(@web.PEER_ADDR_KEY, peer)
  }
  let app = select_app(probe)
  let matched = app.lookup(probe)
  let route_pattern = matched.route_pattern()
  let streaming = matched.is_streaming()
  // A route may declare its own cap, smaller or larger than the default; it
  // applies to the buffered and the streamed body alike.
  let body_cap = matched.body_limit().unwrap_or(default_body_limit)
  let framing = @http.framing_of(request.headers(), is_request=true) catch {
    _ => {
      write_simple(conn, 400, "bad request framing", version, verb)
      return (Early(ParseError, 400), route_pattern)
    }
  }
  // A known length over the cap is decidable from the head alone, so answer
  // before `100 Continue` invites an upload that would be discarded: the
  // interim response is the server's promise that it will take the body.
  // RFC 9110 §10.1.1 explicitly allows a final status instead of 100.
  if framing is @http.Framing::Length(n) && n > body_cap {
    write_simple(conn, 413, "payload too large", version, verb)
    return (Early(BodyTooLarge, 413), route_pattern)
  }
  // `Expect: 100-continue` means the client is waiting for permission before
  // sending the body: answer the interim response first, or the exchange
  // deadlocks. An unsupported expectation is a 417 without reading anything.
  match @http.expect_of(request.headers()) {
    @http.Expect::Continue =>
      // RFC 9110 §10.1.1: a 1.0 request's expectation is ignored, and the
      // interim response is HTTP/1.1-only. Reading the body directly is the
      // correct behavior for a 1.0 peer.
      if version is @http.Http10 {
        ()
      } else {
        conn.write_raw(@http.continue_response()) catch {
          _ => return (Dropped, route_pattern)
        }
      }
    @http.Expect::Unsupported(_) => {
      write_simple(conn, 417, "expectation failed", version, verb)
      return (Early(ExpectationFailed, 417), route_pattern)
    }
    @http.Expect::None => ()
  }
  let web_req = if streaming {
    let deadline = @async.now() + config.body_timeout_ms.to_int64()
    probe.with_payload(conn.body_payload(framing, body_cap, Some(deadline)))
  } else {
    let mut trailers = None
    let on_terminal = if version is @http.Http11 &&
      framing is @http.Framing::Chunked &&
      requested_trailer_names(request.headers()) is Some(names) {
      Some(raw => trailers = collect_h1_request_trailers(names, raw))
    } else {
      None
    }
    let body = @async.with_timeout(
      config.body_timeout_ms,
      async fn() {
        read_request_body_with(framing, conn, body_cap, on_terminal?)
      },
      error=TimeoutSentinel,
    ) catch {
      TimeoutSentinel => {
        write_simple(conn, 408, "request timeout", version, verb)
        return (Early(BodyTimeout, 408), route_pattern)
      }
      // One status map for both paths: an over-limit body is 413 whether the
      // head declared it or the read discovered it, and it is the same
      // condition `HttpError::PayloadTooLarge` reports from a handler.
      @http.BodyError::TooLarge(..) => {
        write_simple(conn, 413, "payload too large", version, verb)
        return (Early(BodyTooLarge, 413), route_pattern)
      }
      _ => {
        write_simple(conn, 400, "bad request body", version, verb)
        return (Early(ParseError, 400), route_pattern)
      }
    }
    let buffered = probe.with_body(body)
    match trailers {
      Some(fields) => buffered.with_completed_trailers(fields)
      None => buffered
    }
  }
  // Reuse the resolution done above; resolving again would run guards twice.
  let response = app.handle_resolved(web_req, matched)
  // Never reuse a connection whose request body the handler did not finish
  // (RFC 9112 §9.3). Returning early should not wait for the rest of an upload.
  if web_req.body_stream() is Some(payload) && !payload.is_exhausted() {
    return (Done(response.header("Connection", "close")), route_pattern)
  }
  (Done(response), route_pattern)
}

///|
/// Connection options from all fields apply, including those supplied by a
/// handler and those added after an early return from an upload.
fn response_closes(response : @web.Response) -> Bool {
  for field in response.inner().headers().get_all("Connection") {
    for token in @http.split_list(field) {
      if @http.ascii_eq_ignore_case(token, "close") {
        return true
      }
    }
  }
  false
}

///|
/// Drive one connection: read heads, read bodies, dispatch, write, repeat.
///
/// Keep-alive follows HTTP/1.1 semantics: persistent unless the peer asked to
/// close or the response requires it. A malformed head ends the connection
/// after a 400.
///
/// The head read is not shielded, so a shutdown cancellation ends an idle or
/// half-read connection immediately. Once a head has been accepted, the body
/// read and dispatch are shielded, and `write_response` protects the produced
/// output. After the request boundary, a cancelled connection does not start
/// another keep-alive request.
pub async fn serve_connection(
  app : @web.App,
  conn : Connection,
  config : Config,
) -> Unit {
  serve_connection_with_app(_ => app, conn, config)
}

///|
/// Serve HTTP/1.x on an existing connection using an app selected per request.
/// Host routing does not configure a listener, protocol negotiation, HTTP/2,
/// or HTTP/3. The caller retains ownership of the connection.
pub async fn serve_host_connection(
  router : @web.HostRouter,
  conn : Connection,
  config : Config,
) -> Unit {
  serve_connection_with_app(req => router.app_for(req), conn, config)
}

///|
async fn serve_connection_with_app(
  select_app : (@web.Request) -> @web.App,
  conn : Connection,
  config : Config,
  decorate_response? : (@web.Response) -> @web.Response,
) -> Unit {
  let mut first = true
  for ;; {
    // Every wait has a deadline: slowloris is a request that trickles bytes
    // forever, and without a bound it occupies a connection slot permanently.
    //
    // A keep-alive connection waiting for its *next* request gets the shorter
    // idle deadline; the first request on a connection gets the head deadline.
    //
    // `with_timeout` (not `with_timeout_opt`) preserves the closure's errors;
    // the `_opt` form silently turns a raised error into a cancellation.
    let wait_ms = if first {
      config.head_timeout_ms
    } else {
      config.idle_timeout_ms
    }
    first = false
    let head_started = @async.now()
    let head = @async.with_timeout(
      wait_ms,
      async fn() { conn.read_head(limits=config.limits) },
      error=TimeoutSentinel,
    ) catch {
      TimeoutSentinel => {
        // On an idle keep-alive connection nothing was sent, so closing is the
        // correct answer; a 408 is only right mid-request.
        if conn.buffered() > 0 {
          write_simple(conn, 408, "request timeout", Http11, Get)
          notify_request_outcome(
            config,
            head_started,
            "",
            "",
            408,
            HeadTimeout,
            None,
            conn.peer_addr(),
          )
        }
        return
      }
      @http.ParseError::TooLarge(_) => {
        write_simple(conn, 431, "request header fields too large", Http11, Get)
        notify_request_outcome(
          config,
          head_started,
          "",
          "",
          431,
          HeaderTooLarge,
          None,
          conn.peer_addr(),
        )
        return
      }
      @http.ParseError::UnexpectedEof =>
        // The peer closed between messages, or mid-head. That is EOF, not a
        // malformed request: answering 400 writes to a socket nobody reads.
        return
      _ => {
        write_simple(conn, 400, "bad request", Http11, Get)
        notify_request_outcome(
          config,
          head_started,
          "",
          "",
          400,
          ParseError,
          None,
          conn.peer_addr(),
        )
        return
      }
    }
    let request = match head {
      HeadOutcome::Closed => return
      HeadOutcome::Ready(r) => r
    }
    // A request that arrived after the shutdown signal is not served. The head
    // read is unprotected, so cancellation normally aborts it; this guard
    // covers a read that completed before the signal was observed.
    if @async.is_being_cancelled() {
      return
    }
    let verb = request.verb()
    let version = request.version()
    let keep_alive = !request.wants_close()
    let outcome_method = verb.text()
    let outcome_path = request.path()
    let request_started = @async.now()
    let (dispatch, route_pattern) = @async.protect_from_cancel(async fn() {
      dispatch_request(select_app, conn, config, request, version, verb)
    })
    let step = match dispatch {
      Dropped => return
      Early(kind, status) => {
        notify_request_outcome(
          config,
          request_started,
          outcome_method,
          outcome_path,
          status,
          kind,
          route_pattern,
          conn.peer_addr(),
        )
        return
      }
      Done(response) => {
        let trailer_unavailable = if version != @http.Http11 {
          Some(501)
        } else if response.trailers() is Some(_) &&
          !request_accepts_trailers(request) {
          Some(406)
        } else {
          None
        }
        let response = prepare_trailer_response(
          response, verb, trailer_unavailable,
        )
        let response = match decorate_response {
          Some(decorate) => decorate(response)
          None => response
        }
        let status = response.inner().status().code
        let step = match config.response_write_observer {
          Some(observer) =>
            write_observed_h1(
              conn, response, version, verb, status, route_pattern, observer,
            )
          None => write_step(conn, response, version, verb)
        }
        notify_request_outcome(
          config,
          request_started,
          outcome_method,
          outcome_path,
          status,
          Completed,
          route_pattern,
          conn.peer_addr(),
        )
        if response_closes(response) {
          return
        }
        step
      }
    }
    match step {
      ServeStep::Abandoned | ServeStep::CloseDelimited => return
      ServeStep::Written => ()
    }
    if !keep_alive {
      return
    }
    // The boundary is over and the shield is released; in a cancelled task the
    // next unprotected await would raise anyway. Stop here instead of starting
    // a request whose response could only be truncated.
    if @async.is_being_cancelled() {
      return
    }
  }
}

///|
/// Read the body once the framing is already known.
async fn read_request_body_with(
  framing : @http.Framing,
  conn : Connection,
  cap : Int64,
  on_terminal? : (BytesView) -> Unit,
) -> Bytes {
  match framing {
    @http.Framing::None => b""
    @http.Framing::Length(n) => conn.read_body(n, limit=cap)
    @http.Framing::Chunked => conn.read_buffered_chunked(cap, on_terminal?)
    @http.Framing::CloseDelimited =>
      raise @http.BodyError::ConflictingFraming(
        "requests cannot be close-delimited",
      )
  }
}

///|
/// Write an error response with a plain-text body.
async fn write_simple(
  conn : Connection,
  code : Int32,
  message : String,
  version : @http.Version,
  verb : @http.Method,
) -> Unit {
  let response = @web.Response::text(message).status(code)
  conn.write_response(response, version, verb) catch {
    _ => ()
  }
}

///|
/// Serve `app` over TLS on a TCP listener until cancelled.
///
/// The certificate and key are PEM files read by OpenSSL; Shanhai's TLS binding
/// resolves OpenSSL at first use, so nothing is linked at build time.
///
/// ALPN is enabled when `config.http2` is set: a client that offers `h2` gets
/// HTTP/2 on the same port, and one that offers only `http/1.1` (or nothing)
/// gets HTTP/1.x. This is what makes a single HTTPS port serve both protocols,
/// which is how every browser expects HTTPS to behave.
///
/// This is the plain entry point: it builds a context with one certificate and
/// delegates to `run_tls_with_context`, which is the one TLS serve body.
pub async fn run_tls(
  app : @web.App,
  cert_path : String,
  key_path : String,
  config~ : Config,
) -> Unit {
  let (ctx, _) = prepare_owned_tls(cert_path, key_path, config)
  defer ctx.close()
  run_tls_with_context(app, ctx, config~)
}

///|
fn prepare_owned_tls(
  cert_path : String,
  key_path : String,
  config : Config,
) -> (@tls.Context, Bool) raise StartError {
  let ctx = @tls.Context::new(cert_path, key_path) catch {
    @tls.TlsError::BadCredentials(msg) =>
      raise StartError("bad TLS credentials: \{msg}")
    @tls.TlsError::OpenSslUnavailable =>
      raise StartError(tls_load_start_message(@tls.load_status()))
    _ => raise StartError("cannot initialise TLS")
  }
  // A host OpenSSL too old for ALPN can still serve HTTP/1.1. Preserve
  // that startup policy, but let managed preflight report the actual result.
  let h2_configured = if config.http2 {
    try {
      ctx.enable_h2()
      true
    } catch {
      _ => false
    }
  } else {
    false
  }
  (ctx, h2_configured)
}

///|
fn tls_load_start_message(status : Int32) -> String {
  match status {
    1 => "OpenSSL is not available on this host"
    2 => "OpenSSL was found but is missing a required TLS adapter symbol"
    _ => "cannot initialise the OpenSSL TLS provider"
  }
}

///|
/// Serve `app` over TLS with a context the caller built.
///
/// This is the one TLS serve body: it carries the startup check, the address,
/// the listener, the accept loop and the TLS handshake. `run_tls` builds a
/// default context and delegates here, so every TLS path has the same
/// cancellation and drain behaviour. The per-connection work is
/// `tls_accept_loop`, which dispatches to the same HTTP/2 or HTTP/1.x drivers
/// as the plaintext path.
///
/// A deployment that serves several hosts registers their certificates with
/// `@tls.Context::add_host` and starts the server here. The context belongs to
/// the caller: it is not closed here, and the registered certificates live as
/// long as it does.
///
/// ALPN is the caller's choice: call `@tls.Context::enable_h2` before serving
/// when the deployment wants HTTP/2 over TLS.
pub async fn run_tls_with_context(
  app : @web.App,
  ctx : @tls.Context,
  config~ : Config,
) -> Unit {
  // Parity with the plaintext path: an invalid route pattern must surface
  // before the port opens, not as a silent 404 later.
  require_valid_routes(app)
  run_tls_selecting_app(_ => app, ctx, config)
}

///|
/// Serve a host router over a caller-owned TLS context. Validate all app
/// routes before binding. TLS certificates and SNI stay configured on the
/// context; HTTP/1 Host and HTTP/2 authority select the app per request.
pub async fn run_host_tls_with_context(
  router : @web.HostRouter,
  ctx : @tls.Context,
  config~ : Config,
) -> Unit raise StartError {
  router.check() catch {
    @web.HttpError::Internal(message) => raise StartError(message)
    _ => raise StartError("invalid host routes")
  }
  run_tls_selecting_app(req => router.app_for(req), ctx, config)
}

///|
async fn run_tls_selecting_app(
  select_app : (@web.Request) -> @web.App,
  ctx : @tls.Context,
  config : Config,
) -> Unit raise StartError {
  let server = bind_listener(config)
  with_drain_deadline(config, async fn() {
    serve_bound_tls(select_app, ctx, config, server) catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
}

///|
async fn serve_bound_tls(
  select_app : (@web.Request) -> @web.App,
  ctx : @tls.Context,
  config : Config,
  server : @socket.TcpServer,
  on_admission_closed? : () -> Unit,
  decorate_response? : (@web.Response) -> @web.Response,
  certificate_reload? : HttpsH3CertificateReload,
) -> Unit {
  serve_connections(server, config, on_admission_closed?, tcp => {
    let generation = pin_managed_certificate(certificate_reload)
    defer release_managed_certificate(generation)
    let selected = match generation {
      Some(value) => value.tls
      None => ctx
    }
    tls_accept_loop(selected, select_app, config, tcp, decorate_response?)
  })
}

///|
/// One TLS connection: handshake, then the HTTP/2 or HTTP/1.x driver.
///
/// The handshake and the drivers' reads are cancellable; the request boundary
/// inside `serve_connection` (and the h2 driver) is what shields accepted work.
/// A shutdown is therefore not held hostage by a peer that connected and went
/// quiet before completing its handshake.
async fn tls_accept_loop(
  ctx : @tls.Context,
  select_app : (@web.Request) -> @web.App,
  config : Config,
  tcp : @socket.Tcp,
  decorate_response? : (@web.Response) -> @web.Response,
) -> Unit {
  let plain = TcpTransport::new(tcp)
  let socket : &Transport = plain
  // Before the handshake succeeds, no TLS transport exists to take care of
  // the socket. This defer also runs on cancellation, not just on errors.
  let mut transferred = false
  defer (if !transferred { socket.close() })
  // The handshake has the same deadline as a request head: a peer that opens
  // the socket and sends half a ClientHello must not hold the slot forever.
  // Mutual TLS is on when the context was configured to verify a client: TLS
  // 1.3 completes the handshake before that decision, so the transport also
  // drops an anonymous peer afterwards.
  let require_client_cert = (ctx.verify_mode() & 0x03) == 0x03
  let tls = TlsTransport::new(
    socket,
    ctx,
    handshake_timeout_ms=config.head_timeout_ms,
    require_client_cert~,
  ) catch {
    _ => return
  }
  transferred = true
  let tls_ref : &Transport = tls
  // Shielded from cancellation: the close_notify flush is a write, and a
  // cancelled write would truncate the alert the peer needs to see an orderly
  // close.
  defer (@async.protect_from_cancel(async fn() { tls.close_gracefully() }) catch {
    _ => ()
  })
  serve_tls_transport(
    select_app,
    tls_ref,
    config,
    tls.alpn_selected(),
    decorate_response?,
  )
}

///|
/// Dispatch an already negotiated TLS transport; its caller retains ownership.
async fn serve_tls_transport(
  select_app : (@web.Request) -> @web.App,
  transport : &Transport,
  config : Config,
  alpn : String?,
  decorate_response? : (@web.Response) -> @web.Response,
) -> Unit {
  // Dispatch on the negotiated protocol. `h2` is a binary framing layer
  // entirely unlike HTTP/1.x, so it gets its own driver rather than a branch
  // inside the HTTP/1.x one.
  if config.http2 && alpn is Some("h2") {
    serve_h2_with_app(
      select_app,
      transport,
      b"",
      idle_timeout_ms=config.idle_timeout_ms,
      request_observer?=config.request_observer,
      response_write_observer?=config.response_write_observer,
      decorate_response?,
    ) catch {
      _ => ()
    }
  } else {
    let conn = Connection::new(transport)
    serve_connection_with_app(select_app, conn, config, decorate_response?) catch {
      _ => ()
    }
  }
}

///|
/// Errors raised before a server can start serving.
#derive(Debug)
pub(all) suberror StartError {
  /// A required resource could not be initialised.
  StartError(String)
}

///|
/// Reject a route table that cannot be served, before the port opens.
///
/// `App::check` raises `HttpError::Internal` with the diagnostic: invalid
/// patterns first, then unreachable registrations. Forward that text verbatim;
/// rebuilding the message here would report a new failure reason as if it were
/// an invalid pattern.
fn require_valid_routes(app : @web.App) -> Unit raise StartError {
  app.check() catch {
    @web.RouteError::BadPattern(_) =>
      raise StartError(
        "invalid route patterns: " + app.invalid_patterns().join(", "),
      )
    @web.HttpError::Internal(message) => raise StartError(message)
    err => raise StartError(err.to_string())
  }
}

///|
/// Listen and serve plaintext, raising `StartError` for bind problems so a main
/// function can report them rather than dying inside the runtime.
pub async fn run_with(
  app : @web.App,
  config~ : Config,
) -> Unit raise StartError {
  // A pattern registered with `try_route` may be invalid, or a registration
  // may never receive a request; surface either before the port opens rather
  // than as a silent 404 later.
  require_valid_routes(app)
  let server = bind_listener(config)
  // The deadline is installed around the serve body, not around `run*`: the
  // listener is already bound here, so a bind failure is still a `StartError`
  // and the drain bound is the serve body's concern.
  with_drain_deadline(config, async fn() {
    serve_forever(app, server, config) catch {
      _ => ()
    }
  }) catch {
    // The drain deadline itself does not raise; this keeps the call site's
    // error surface `StartError`-only.
    _ => ()
  }
}

///|
pub fn StartError::to_string(self : StartError) -> String {
  match self {
    StartError(m) => m
  }
}

///|
/// Distinguishes "the deadline fired" from "the peer sent something bad" when
/// wrapping a read in `with_timeout`.
priv suberror TimeoutSentinel
