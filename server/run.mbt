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
  server.run_forever(
    tcp => {
      // Graceful shutdown: the runtime cancels task groups cooperatively. A
      // request already being served is shielded so the response reaches the
      // client; a connection idle between requests is not, so it ends promptly.
      let wrapper = TcpTransport::new(tcp)
      let transport : &Transport = wrapper
      @async.protect_from_cancel(async fn() {
        // A plaintext connection may be HTTP/1.x or HTTP/2 with prior knowledge.
        // The two are distinguishable by the first bytes on the wire: the HTTP/2
        // preface starts with `PRI * HTTP/2.0`, which is not a valid HTTP/1.x
        // request line. Detecting it here means one port serves both, with no
        // separate h2c entry point to configure.
        let sniffed = sniff_h2(transport) catch { _ => (false, b"") }
        let (is_h2, prefix) = sniffed
        let conn = Connection::with_prefix(transport, prefix)
        if is_h2 {
          serve_h2_with_prefix(
            app,
            transport,
            prefix,
            idle_timeout_ms=config.idle_timeout_ms,
          )
        } else {
          serve_connection(app, conn, config)
        }
      }) catch {
        _ => ()
      }
      Transport::close(wrapper)
    },
    max_connections=config.max_connections,
  )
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
/// Drive one connection: read heads, read bodies, dispatch, write, repeat.
///
/// Keep-alive follows HTTP/1.1 semantics: persistent unless the peer asked to
/// close or the response requires it. A malformed head ends the connection
/// after a 400.
pub async fn serve_connection(
  app : @web.App,
  conn : Connection,
  config : Config,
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
        }
        return
      }
      @http.ParseError::TooLarge(_) => {
        write_simple(conn, 431, "request header fields too large", Http11, Get)
        return
      }
      // EOF is not a malformed request: the peer ended the stream before a
      // head was complete, so there is no one to answer. Writing a 400 here
      // would fail on the closed socket (TLS turns that into an error) for a
      // peer that merely hung up.
      @http.ParseError::UnexpectedEof => return
      _ => {
        write_simple(conn, 400, "bad request", Http11, Get)
        return
      }
    }
    let request = match head {
      HeadOutcome::Closed => return
      HeadOutcome::Ready(r) => r
    }
    let verb = request.verb()
    let version = request.version()
    let keep_alive = !request.wants_close()
    // RFC 9112 §3.2: an HTTP/1.1 request must carry exactly one Host field
    // unless it used absolute-form (whose authority already implies one). A
    // missing, empty, or duplicated Host is a host-header-injection and
    // cache-poisoning primitive, so it is a 400 rather than a default.
    if !host_is_valid(request) {
      write_simple(conn, 400, "bad request: invalid host", version, verb)
      return
    }
    // Decide the route *before* touching the body: a streaming route gets the
    // connection, a buffered route gets the bytes. Reading first would defeat
    // the point of streaming.
    let probe = @web.Request::new(request, [])
    let matched = app.lookup(probe)
    let streaming = matched.is_streaming()
    // A route may declare its own cap, smaller or larger than the default; it
    // applies to the buffered and the streamed body alike.
    let body_cap = matched.body_limit().unwrap_or(default_body_limit)
    let framing = @http.framing_of(request.headers(), is_request=true) catch {
      _ => {
        write_simple(conn, 400, "bad request framing", version, verb)
        return
      }
    }
    // A known length over the cap is decidable from the head alone, so answer
    // before `100 Continue` invites an upload that would be discarded: the
    // interim response is the server's promise that it will take the body.
    // RFC 9110 §10.1.1 explicitly allows a final status instead of 100.
    if framing is @http.Framing::Length(n) && n > body_cap {
      write_simple(conn, 413, "payload too large", version, verb)
      return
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
            _ => return
          }
        }
      @http.Expect::Unsupported(_) => {
        write_simple(conn, 417, "expectation failed", version, verb)
        return
      }
      @http.Expect::None => ()
    }
    let web_req = if streaming {
      @web.Request::new(request, []).with_payload(
        conn.stream_body(framing, limit=body_cap),
      )
    } else {
      let body = @async.with_timeout(
        config.body_timeout_ms,
        async fn() { read_request_body_with(request, framing, conn, body_cap) },
        error=TimeoutSentinel,
      ) catch {
        TimeoutSentinel => {
          write_simple(conn, 408, "request timeout", version, verb)
          return
        }
        // One status map for both paths: an over-limit body is 413 whether the
        // head declared it or the read discovered it, and it is the same
        // condition `HttpError::PayloadTooLarge` reports from a handler.
        @http.BodyError::TooLarge(..) => {
          write_simple(conn, 413, "payload too large", version, verb)
          return
        }
        _ => {
          write_simple(conn, 400, "bad request body", version, verb)
          return
        }
      }
      @web.Request::new(request.with_body(body), [])
    }
    // The peer's address, for a rate limiter, an audit log, or a per-IP policy.
    match conn.peer_addr() {
      Some(addr) => web_req.extensions().set(@web.PEER_ADDR_KEY, addr)
      None => ()
    }
    // Reuse the resolution done above; resolving again would run guards twice.
    let response = app.handle_resolved(web_req, matched)
    conn.write_response(response, version, verb) catch {
      _ => return
    }
    if !keep_alive {
      return
    }
  }
}

///|
/// Read the body once the framing is already known.
async fn read_request_body_with(
  _request : @http.Request,
  framing : @http.Framing,
  conn : Connection,
  cap : Int64,
) -> Bytes {
  match framing {
    @http.Framing::None => b""
    @http.Framing::Length(n) => conn.read_body(n, limit=cap)
    @http.Framing::Chunked => conn.read_chunked(limit=cap)
    @http.Framing::CloseDelimited =>
      raise @http.BodyError::ConflictingFraming(
        "requests cannot be close-delimited",
      )
  }
}

///|
/// Whether the request carries a Host field the server can trust.
///
/// HTTP/1.0 has no Host requirement, so its requests pass. For HTTP/1.1 an
/// absolute-form request-target supplies the authority, which RFC 9112 §3.2
/// accepts in place of a Host field; otherwise exactly one non-empty Host is
/// required.
fn host_is_valid(request : @http.Request) -> Bool {
  match request.version() {
    @http.Http10 => true
    @http.Http11 => {
      let absolute = request.target().has_prefix("http://") ||
        request.target().has_prefix("https://") ||
        request.target().has_prefix("HTTP://") ||
        request.target().has_prefix("HTTPS://")
      if absolute {
        return true
      }
      match request.headers().get_all("Host") {
        [only] => only.trim().length() > 0
        _ => false
      }
    }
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
pub async fn run_tls(
  app : @web.App,
  cert_path : String,
  key_path : String,
  config~ : Config,
  sni? : @tls.SniCert,
  mtls_ca? : String,
) -> Unit {
  let ctx = @tls.Context::new(cert_path, key_path) catch {
    @tls.TlsError::BadCredentials(msg) =>
      raise StartError("bad TLS credentials: \{msg}")
    @tls.TlsError::OpenSslUnavailable =>
      raise StartError("OpenSSL is not available on this host")
    _ => raise StartError("cannot initialise TLS")
  }
  // A second hostname's certificate, selected by SNI at handshake time.
  match sni {
    Some(entry) =>
      ctx.add_sni_cert(
        name=entry.name,
        cert_path=entry.cert_path,
        key_path=entry.key_path,
      ) catch {
        @tls.TlsError::BadCredentials(m) =>
          raise StartError("cannot add SNI certificate: \{m}")
        @tls.TlsError::OpenSslUnavailable =>
          raise StartError("SNI needs OpenSSL")
        @tls.TlsError::Protocol(m) =>
          raise StartError("cannot add SNI certificate: \{m}")
      }
    None => ()
  }
  // A CA file turns on mutual TLS: a client without a certificate signed by it
  // cannot complete the handshake.
  match mtls_ca {
    Some(ca) =>
      ctx.require_client_cert(ca_file=ca) catch {
        @tls.TlsError::Protocol(m) =>
          raise StartError("cannot enable client verification: \{m}")
        @tls.TlsError::BadCredentials(m) =>
          raise StartError("client verification: \{m}")
        @tls.TlsError::OpenSslUnavailable =>
          raise StartError("client verification needs OpenSSL")
      }
    None => ()
  }
  // Mutual TLS is a silent failure if the mode did not stick: a client with no
  // certificate would still be served. A startup check turns that into an error.
  if mtls_ca is Some(_) && ctx.verify_mode() != 3 {
    raise StartError("client verification did not take effect")
  }
  if config.http2 {
    // A host OpenSSL too old for ALPN can still serve HTTP/1.1. Degrading is
    // the right answer; refusing to start is not.
    ctx.enable_h2() catch {
      _ => ()
    }
  }
  // Parity with the plaintext path: an invalid route pattern must surface
  // before the port opens, not as a silent 404 later.
  app.check() catch {
    _ =>
      raise StartError(
        "invalid route patterns: " + app.invalid_patterns().join(", "),
      )
  }
  let addr = @socket.Addr::parse("\{config.host}:\{config.port}") catch {
    _ => raise StartError("bad listen address: \{config.host}:\{config.port}")
  }
  let server = @socket.TcpServer(
    addr,
    reuse_addr=config.reuse_addr,
    reuse_port_lb=config.reuse_port,
  ) catch {
    _ => raise StartError("cannot bind \{config.host}:\{config.port}")
  }
  server.run_forever(
    tcp => {
      // Parity with `serve_forever`: an in-flight request is shielded from the
      // shutdown cancellation, so HTTPS does not truncate responses on SIGTERM
      // while plaintext drains.
      @async.protect_from_cancel(async fn() {
        let plain = TcpTransport::new(tcp)
        let socket : &Transport = plain
        let tls = TlsTransport::new(
          socket,
          ctx,
          handshake_timeout_ms=config.head_timeout_ms,
          require_client_cert=mtls_ca is Some(_),
        ) catch {
          _ => return
        }
        let tls_ref : &Transport = tls
        // Shielded from cancellation: the close_notify flush is a write, and a
        // cancelled write would truncate the alert the peer needs to see an
        // orderly close.
        defer (@async.protect_from_cancel(async fn() { tls.close_gracefully() }) catch {
          _ => ()
        })
        let alpn = tls.alpn_selected()
        // Dispatch on the negotiated protocol. `h2` is a binary framing layer
        // entirely unlike HTTP/1.x, so it gets its own driver rather than a
        // branch inside the HTTP/1.x one.
        if config.http2 && alpn is Some("h2") {
          serve_h2(app, tls_ref) catch {
            _ => ()
          }
        } else {
          let conn = Connection::new(tls_ref)
          serve_connection(app, conn, config) catch {
            _ => ()
          }
        }
      }) catch {
        _ => ()
      }
    },
    max_connections=config.max_connections,
  )
}

///|
/// Errors raised before a server can start serving.
#derive(Debug)
pub(all) suberror StartError {
  /// A required resource could not be initialised.
  StartError(String)
}

///|
/// Listen and serve plaintext, raising `StartError` for bind problems so a main
/// function can report them rather than dying inside the runtime.
pub async fn run_with(
  app : @web.App,
  config~ : Config,
) -> Unit raise StartError {
  // A pattern registered with `try_route` may be invalid; surface it before the
  // port opens rather than as a silent 404 later.
  app.check() catch {
    _ =>
      raise StartError(
        "invalid route patterns: " + app.invalid_patterns().join(", "),
      )
  }
  let addr = @socket.Addr::parse("\{config.host}:\{config.port}") catch {
    _ => raise StartError("bad listen address: \{config.host}:\{config.port}")
  }
  let server = @socket.TcpServer(
    addr,
    reuse_addr=config.reuse_addr,
    reuse_port_lb=config.reuse_port,
  ) catch {
    _ => raise StartError("cannot bind \{config.host}:\{config.port}")
  }
  serve_forever(app, server, config) catch {
    err => raise StartError("server stopped: \{err}")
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
