///|
/// The HTTP/3 server driver.
///
/// One UDP socket serves many QUIC connections. Each incoming datagram is routed
/// by destination connection ID. Only a QUIC v1 Initial starts a new
/// connection. Inside a connection, the HTTP/3 layer (quiche)
/// turns streams into events, and this file maps those events to the same `App`
/// that serves HTTP/1.x and HTTP/2.
///
/// The transport is quiche's (see `quic/`); what is Shanhai's is the request
/// mapping, the flow-control accounting, and the server loop.

///|
/// Run an HTTP/3 server on `config`'s host and port.
///
/// Requires libquiche at run time. A host without it gets a `StartError`, not a
/// silent fallback: a caller that asked for HTTP/3 should know it is not
/// serving it.
pub async fn run_h3(
  app : @web.App,
  cert_path : String,
  key_path : String,
  config~ : Config,
) -> Unit {
  run_h3_selecting_app(
    _ => app,
    () => require_valid_routes(app),
    cert_path,
    key_path,
    config,
  )
}

///|
/// Serve exact-host applications over HTTP/3. The parsed authority selects the
/// application; the listener still presents one caller-supplied certificate.
pub async fn run_host_h3(
  router : @web.HostRouter,
  cert_path : String,
  key_path : String,
  config~ : Config,
) -> Unit {
  run_h3_selecting_app(
    req => router.app_for(req),
    () => {
      router.check() catch {
        @web.HttpError::Internal(message) => raise StartError(message)
        _ => raise StartError("invalid host routes")
      }
    },
    cert_path,
    key_path,
    config,
  )
}

///|
async fn run_h3_selecting_app(
  select_app : (@web.Request) -> @web.App,
  validate : () -> Unit raise,
  cert_path : String,
  key_path : String,
  config : Config,
) -> Unit {
  check_listener_limits(config)
  require_h3_provider()
  validate()
  let qconfig = prepare_h3_config(cert_path, key_path, config)
  defer qconfig.close()
  let server = bind_h3_listener(config.host, config.port)
  defer server.close()
  with_drain_deadline(config, async fn() {
    let draining = @ref.Ref(false)
    @async.with_task_group(outer => {
      let owner = outer.spawn(no_wait=true, () => {
        @async.protect_from_cancel(() => {
          serve_bound_h3(select_app, server, qconfig, config, draining)
        })
      })
      let completed = @async.handle_cancellation(() => owner.wait())
      if completed is None {
        draining.val = true
        @async.protect_from_cancel(() => owner.wait())
      }
    }) catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
}

///|
fn require_h3_provider() -> Unit raise StartError {
  if !@quic.available() {
    raise StartError(
      "HTTP/3 requires libquiche (set SHANHAI_QUICHE_LIB or install it)",
    )
  }
}

///|
fn prepare_h3_config(
  cert_path : String,
  key_path : String,
  config : Config,
) -> @quic.Config raise StartError {
  let qconfig = @quic.Config::new(
    cert_path~,
    key_path~,
    idle_ms=config.idle_timeout_ms,
  ) catch {
    err =>
      match err {
        @quic.QuicError::Config(m) => raise StartError("QUIC config: " + m)
        @quic.QuicError::Unavailable =>
          raise StartError("libquiche unavailable")
        _ => raise StartError("cannot create QUIC config")
      }
  }
  qconfig
}

///|
fn bind_h3_listener(
  host : String,
  port : Int32,
) -> @quic.UdpServer raise StartError {
  let server = @quic.UdpServer::bind(host~, port~) catch {
    _ => raise StartError("cannot bind UDP \{host}:\{port}")
  }
  server
}

///|
async fn serve_bound_h3(
  select_app : (@web.Request) -> @web.App,
  server : @quic.UdpServer,
  qconfig : @quic.Config,
  config : Config,
  draining : @ref.Ref[Bool],
  certificate_reload? : HttpsH3CertificateReload,
) -> Unit {
  @async.with_task_group(group => {
    h3_serve_loop(
      select_app,
      server,
      qconfig,
      config.max_connections,
      group,
      config.request_observer,
      draining,
      response_write_observer?=config.response_write_observer,
      certificate_reload?,
    )
  })
}

///|
/// The UDP receive loop: route datagrams to QUIC connections, run their
/// timers, and serve the HTTP/3 streams. `run_h3` owns the socket and wraps
/// this loop in the drain deadline.
async fn h3_serve_loop(
  select_app : (@web.Request) -> @web.App,
  server : @quic.UdpServer,
  qconfig : @quic.Config,
  max_connections : Int32,
  group : @async.TaskGroup,
  observer : @web.RequestObserver?,
  draining : @ref.Ref[Bool],
  response_write_observer? : (@web.WireProtocol, Int32, String?) -> Unit raise,
  certificate_reload? : HttpsH3CertificateReload,
) -> Unit {
  // One owner per connection. An Initial retransmission also needs the
  // original destination ID, but its alias must not run a second timer.
  let active : Map[String, H3Connection] = Map([])
  let initials : Map[String, H3Connection] = Map([])
  // Do not release native handles before every response worker has exited.
  group.add_defer(() => {
    for state in active.values() {
      state.close_native()
    }
  })
  let wake_owner = @async.Cond::Cond()
  let supports_continue = @quic.supports_h3_additional_headers()
  let body_scratch = Bytes::from_array(FixedArray::make(16384, b'\x00'))
  let mut received = 0
  for ;; {
    if draining.val {
      h3_progress_drain(active, initials)
      if active.is_empty() {
        return
      }
    }
    let (packet, peer) = server.recv_raw() catch {
      _ => {
        @async.sleep(5)
        continue
      }
    }
    if packet.length() == 0 || received >= 32 {
      // Run timers and yield even if another connection keeps UDP busy.
      h3_tick(select_app, group, active, initials, body_scratch, draining.val)
      received = 0
      if packet.length() == 0 {
        let _ = @async.with_timeout_opt(5, () => wake_owner.wait())
        continue
      }
      @async.pause()
    }
    received = received + 1
    let key = match parse_cids(packet) {
      Some((_, dcid)) => @util.hex(dcid)
      None if packet.length() >= 9 && (packet[0].to_int() & 0x80) == 0 =>
        @util.hex(packet[1:9])
      None => continue
    }
    let state = match active.get(key) {
      Some(c) => c
      None => {
        // RFC 9000 §§5.2.2, 14.1 and 17.2.2: a new server connection
        // starts with a v1 Initial, never an unknown short-header packet.
        guard packet.length() >= 1200 &&
          (packet[0].to_int() & 0xf0) == 0xc0 &&
          packet[1:5] == b"\x00\x00\x00\x01" &&
          packet[5].to_int() >= 8 else {
          continue
        }
        let initial_key = @util.hex(peer) + ":" + key
        match initials.get(initial_key) {
          Some(c) => c
          None => {
            if draining.val {
              continue
            }
            if active.length() >= max_connections {
              continue
            }
            let scid = @quic.random_cid(8)
            let server_key = @util.hex(scid)
            if active.contains(server_key) {
              continue
            }
            // No Retry was issued, so quiche must not advertise a Retry ID.
            let generation = pin_managed_certificate(certificate_reload)
            let config = match generation {
              Some(value) => value.quic
              None => qconfig
            }
            let conn = @quic.Conn::accept_raw(
              config,
              scid~,
              odcid=b"",
              server,
              peer,
            ) catch {
              _ => {
                release_managed_certificate(generation)
                continue
              }
            }
            let fresh : H3Connection = {
              conn,
              generation,
              pending: Map([]),
              workers: Map([]),
              outbound: Map([]),
              continues: Map([]),
              supports_continue,
              wake_owner,
              read_repoll: false,
              last_admitted: -4L,
              goaway_complete: false,
              quiet_since: None,
              quiet_sweeps: 0,
              server,
              out: Bytes::from_array(FixedArray::make(2048, b'\x00')),
              peer,
              initial_key,
              server_key,
              observer,
              response_write_observer,
            }
            active[server_key] = fresh
            initials[initial_key] = fresh
            fresh
          }
        }
      }
    }
    let rc = state.conn.feed_raw(packet, server, peer)
    if rc >= 0 {
      state.peer = peer
    }
    if state.conn.is_established() && !state.conn.h3_ready() {
      state.conn.enable_h3() catch {
        _ => {
          h3_release(state, active, initials)
          continue
        }
      }
    }
    state.read_repoll = false
    serve_ready(select_app, state, group, body_scratch, draining.val)
    state.advance_reads(body_scratch)
    state.advance_writes(retry=rc >= 0)
    state.flush()
  }
}

///|
/// Release both routes to the same native connection, including after the
/// transport's idle or draining deadline expires (RFC 9000 §10).
fn h3_release(
  state : H3Connection,
  active : Map[String, H3Connection],
  initials : Map[String, H3Connection],
) -> Unit {
  active.remove(state.server_key)
  initials.remove(state.initial_key)
  for req in state.pending.values() {
    if req.inbound is Some(input) {
      input.close()
    }
  }
  for out in state.outbound.values() {
    out.close()
  }
  for task in state.workers.values() {
    task.cancel()
  }
  state.close_native()
}

///|
fn H3Connection::close_native(self : H3Connection) -> Unit {
  self.conn.close()
  let generation = self.generation
  self.generation = None
  release_managed_certificate(generation)
}

///|
fn h3_tick(
  select_app : (@web.Request) -> @web.App,
  group : @async.TaskGroup,
  active : Map[String, H3Connection],
  initials : Map[String, H3Connection],
  body_scratch : Bytes,
  draining : Bool,
) -> Unit {
  let expired = []
  for state in active.values() {
    if state.conn.timeout_nanos() is Some(0L) {
      state.conn.on_timeout()
      state.advance_writes(retry=true)
      state.flush()
    }
    if state.read_repoll && !state.conn.is_closed() {
      state.read_repoll = false
      serve_ready(select_app, state, group, body_scratch, draining)
    }
    state.advance_reads(body_scratch)
    state.advance_writes(retry=false)
    if state.conn.is_closed() {
      expired.push(state)
    }
  }
  for state in expired {
    h3_release(state, active, initials)
  }
}

///|
/// A QUIC connection plus the requests whose bodies are still arriving.
priv struct H3Connection {
  conn : @quic.Conn
  mut generation : ManagedCertificateGeneration?
  pending : Map[Int64, PendingRequest]
  workers : Map[Int64, @async.Task[Unit]]
  outbound : Map[Int64, H3Outbound]
  continues : Map[Int64, H3Continue]
  supports_continue : Bool
  wake_owner : @async.Cond
  mut read_repoll : Bool
  mut last_admitted : Int64
  mut goaway_complete : Bool
  mut quiet_since : @bench.Timestamp?
  mut quiet_sweeps : Int32
  server : @quic.UdpServer
  out : Bytes
  mut peer : Bytes
  initial_key : String
  server_key : String
  observer : @web.RequestObserver?
  response_write_observer : ((@web.WireProtocol, Int32, String?) -> Unit raise)?
}

///|
/// A request whose body is still arriving.
priv struct PendingRequest {
  trailer_names : Array[String]?
  mut completion_fields : Array[(String, String)]?
  mut got_trailers : Bool
  /// Resolve guards once, before reading the first body chunk.
  route : (@web.App, @web.Request, @web.Resolved)?
  body : @buffer.Buffer
  mut inbound : H3Inbound?
  /// The matched route's body cap (or the server default).
  cap : Int64
  /// Set when the accumulated body exceeded `cap`; the request is answered
  /// 413 when it finishes.
  mut overflow : Bool
  /// When the request head arrived, for outcome duration.
  started : Int64
  /// Raw header values used when a malformed request never becomes a route.
  method_text : String
  path_text : String
}

///|
/// Both connection ids of a QUIC long-header packet: (scid, dcid).
fn parse_cids(packet : Bytes) -> (Bytes, Bytes)? {
  if packet.length() < 6 {
    return None
  }
  // A long header has the high bit set in the first byte.
  if (packet[0].to_int() & 0x80) == 0 {
    return None
  }
  let dcid_len = packet[5].to_int()
  let dcid_start = 6
  let scid_len_pos = dcid_start + dcid_len
  if dcid_len <= 0 || dcid_len > 20 || scid_len_pos >= packet.length() {
    return None
  }
  let scid_len = packet[scid_len_pos].to_int()
  let scid_start = scid_len_pos + 1
  if scid_len > 20 || scid_start + scid_len > packet.length() {
    return None
  }
  Some(
    (
      packet[scid_start:scid_start + scid_len].to_owned(),
      packet[dcid_start:dcid_start + dcid_len].to_owned(),
    ),
  )
}

///|
/// Flush synchronously after each write, including SSE events that may be
/// followed by a long pause. All calls run on the listener's event loop.
fn H3Connection::flush(self : H3Connection) -> Unit {
  if self.conn.is_closed() {
    return
  }
  for ;; {
    match self.conn.send_packet(self.out) {
      None => return
      Some(n) => self.server.send_raw(self.out[:n], self.peer)
    }
  }
}

///|
fn PendingRequest::new(
  select_app : (@web.Request) -> @web.App,
  headers : Array[(String, String)],
) -> PendingRequest {
  let mut method_text = ""
  let mut path_text = ""
  for pair in headers {
    if pair.0 == ":method" {
      method_text = pair.1
    } else if pair.0 == ":path" {
      path_text = pair.1
    }
  }
  let route = match to_web_request(headers, b"") {
    Some(request) => {
      let app = select_app(request)
      Some((app, request, app.lookup(request)))
    }
    None => None
  }
  let cap = match route {
    Some((_, _, matched)) => matched.body_limit().unwrap_or(default_body_limit)
    None => default_body_limit
  }
  {
    trailer_names: match route {
      Some((_, request, matched)) if !matched.is_streaming() =>
        requested_trailer_names(request.inner().headers())
      _ => None
    },
    completion_fields: None,
    got_trailers: false,
    route,
    body: @buffer.Buffer(),
    inbound: None,
    cap,
    overflow: false,
    started: @async.now(),
    method_text,
    path_text,
  }
}

///|
fn PendingRequest::append(self : PendingRequest, chunk : Bytes) -> Unit {
  if self.body.length().to_int64() + chunk.length().to_int64() > self.cap {
    self.overflow = true
  } else if !self.overflow {
    self.body.write_bytesview(chunk)
  }
}

///|
/// Demultiplex without awaiting any application handler. A producer waiting
/// for the peer's flow-control credit must not block the UDP receive loop.
fn serve_ready(
  select_app : (@web.Request) -> @web.App,
  state : H3Connection,
  group : @async.TaskGroup,
  body_scratch : Bytes,
  draining : Bool,
) -> Unit {
  for ;; {
    let next = try {
      if state.supports_continue {
        state.conn.next_event_with_header_hint()
      } else {
        state.conn.next_event().map(event => (event, None))
      }
    } catch {
      _ => return
    }
    guard next is Some((event, more_frames)) else { break }
    match event {
      @quic.Event::Headers(stream_id~, headers~) => {
        // Keep admission through receive termination and the response worker.
        // A trailing block cannot start a new request even if it arrives
        // after the receive and response records were retired.
        let admits = !draining ||
          (state.drain_cutoff() is Some(cutoff) && stream_id < cutoff)
        if admits &&
          !state.pending.contains(stream_id) &&
          !state.workers.contains(stream_id) &&
          headers.any(pair => pair.0 == ":method") {
          if !draining {
            state.last_admitted = state.last_admitted.max(stream_id)
          }
          // A late admitted request starts a new quiet period after completion.
          state.quiet_since = None
          state.quiet_sweeps = 0
          let pending = PendingRequest::new(select_app, headers)
          pending.admit_stream(state.wake_owner)
          state.pending[stream_id] = pending
          if state.supports_continue && pending.wants_continue(more_frames) {
            state.continues[stream_id] = ContinueQueued
          }
          if pending.inbound is Some(_) {
            start_h3_worker(state, group, stream_id, pending)
          }
        } else if state.pending.get(stream_id) is Some(pending) &&
          pending.trailer_names is Some(names) {
          // A trailer block is not a new request or a completion notification.
          // Only the actual provider Finished event dispatches this buffer.
          pending.completion_fields = if pending.got_trailers {
            None
          } else {
            collect_request_trailers(names, headers)
          }
          pending.got_trailers = true
        }
      }
      @quic.Event::Data(stream_id~) => {
        // Drain all available bytes before waiting for the next Data event.
        let pending = state.pending.get(stream_id)
        if pending is Some({ inbound: Some(input), .. }) {
          input.data_ready = true
          continue
        }
        while (state.conn.read_body_bounded(
                stream_id,
                body_scratch,
                max_len=body_scratch.length(),
              ) catch {
                _ => None
              })
              is Some(chunk) {
          if pending is Some(p) {
            p.append(chunk)
          }
        }
      }
      @quic.Event::Finished(stream_id~) => {
        // An already complete request no longer needs permission to send
        // DATA. Keep any interim head the provider already accepted.
        if state.continues.get(stream_id)
          is Some(ContinueQueued | ContinueBlocked) {
          state.continues.remove(stream_id)
        }

        if state.pending.get(stream_id) is Some(p) {
          if p.inbound is Some(input) {
            input.finished = true
          } else {
            state.pending.remove(stream_id)
            start_h3_worker(state, group, stream_id, p)
          }
        }
      }
      @quic.Event::Reset(stream_id~) => {
        if state.pending.get(stream_id) is Some({ inbound: Some(input), .. }) {
          // A peer should reset just its request sender in response to our
          // acknowledged STOP_SENDING. The response direction still belongs
          // to the existing worker; do not reset it or wake it as failed.
          if input.stopped {
            continue
          }
          input.close()
        }
        state.pending.remove(stream_id)
        state.continues.remove(stream_id)
        if state.outbound.get(stream_id) is Some(out) {
          out.close()
          state.conn.cancel_response(stream_id)
        }
        if state.workers.get(stream_id) is Some(task) {
          task.cancel()
        }
      }
      @quic.Event::Goaway(_) => return
    }
  }
}

///|
fn start_h3_worker(
  state : H3Connection,
  group : @async.TaskGroup,
  stream_id : Int64,
  pending : PendingRequest,
) -> Unit {
  let out = H3Outbound::new(state.wake_owner, state.supports_continue)
  state.outbound[stream_id] = out
  state.workers[stream_id] = group.spawn(no_wait=true, allow_failure=true, () => {
    defer {
      state.pending.remove(stream_id)
      state.continues.remove(stream_id)
      state.outbound.remove(stream_id)
      state.workers.remove(stream_id)
    }
    write_h3_response(
      out,
      state.observer,
      pending,
      response_write_observer?=state.response_write_observer,
    ) catch {
      _ => if !out.closed { ignore(out.submit(Abandon)) }
    }
  })
}

///|
/// Turn HTTP/3 request headers into a framework request. Returns `None` for a
/// request that is not a valid origin request.
fn to_web_request(
  headers : Array[(String, String)],
  body : Bytes,
) -> @web.Request? {
  let mut verb = ""
  let mut target = ""
  let mut scheme = ""
  let mut authority : String? = None
  let http_headers = @http.Headers::new()
  for pair in headers {
    let (name, value) = pair
    match name {
      ":method" => verb = value
      ":path" => target = value
      ":scheme" => scheme = value
      ":authority" => authority = Some(value)
      // Peer input from QPACK. `add` aborts on a field that cannot go on the
      // wire, and one crafted request must not kill the process; a field that
      // is not a valid token is dropped and the request fails its own checks.
      _ =>
        if !name.has_prefix(":") &&
          @http.valid_field_name(name) &&
          @http.valid_field_value(value) {
          http_headers.add_unchecked(name, value)
        }
    }
  }
  if verb.length() == 0 || target.length() == 0 || scheme.length() == 0 {
    return None
  }
  // HTTP/3 can split Cookie for compression. Generic applications receive
  // the original single field in wire order (RFC 9114 §4.2.1).
  let cookies = http_headers.get_all("cookie")
  if cookies.length() > 1 {
    http_headers.set("cookie", cookies.join("; "))
  }
  apply_authority(http_headers, authority)
  // A `:method` that is not a valid token is malformed, not GET. Coercing it
  // would let the request reach a GET route under a method the client never
  // sent (RFC 9110 §9).
  let parsed_verb = match @http.Method::parse(verb) {
    Some(v) => v
    None => return None
  }
  Some(
    @web.Request::new(
      @http.Request::new(
        verb=parsed_verb,
        target~,
        version=@http.Http11,
        headers=http_headers,
        body~,
      ),
      [],
    ).with_wire_protocol(@web.WireProtocol::Http3),
  )
}

///|
/// Dispatch the already resolved route. Only admitted streaming requests
/// use a Payload; upgrades are not supported by this driver.
async fn PendingRequest::dispatch(
  self : PendingRequest,
) -> (@http.Method, @web.Response) {
  guard self.route is Some((app, req, matched)) else {
    return (@http.Method::Get, @web.Response::new(400))
  }
  let verb = req.verb()
  // An over-cap declared-length streaming request is not admitted to a
  // Payload. If its completed body exceeded the route cap, report 413,
  // not the unsupported-stream fallback.
  if self.overflow {
    return (verb, @web.Response::new(413))
  }
  if matched.is_streaming() && self.inbound is None {
    return (verb, @web.Response::new(501))
  }
  let response = if self.inbound is Some(input) {
    let response = app.handle_resolved(
      req.with_payload(input.payload()),
      matched,
    )
    input.finish_handler()
    response
  } else {
    let body = self.body.to_bytes()
    let buffered = req.with_body(body)
    let request = if self.completion_fields is Some(fields) &&
      request_trailer_length_matches(
        buffered.inner().headers(),
        body.length().to_int64(),
      ) {
      buffered.with_completed_trailers(fields)
    } else {
      buffered
    }
    app.handle_resolved(request, matched)
  }
  if response.take_upgrade() is Some(_) {
    return (verb, @web.Response::new(501))
  }
  (verb, response)
}
