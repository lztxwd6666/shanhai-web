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
  check_listener_limits(config)
  if !@quic.available() {
    raise StartError(
      "HTTP/3 requires libquiche (set SHANHAI_QUICHE_LIB or install it)",
    )
  }
  require_valid_routes(app)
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
  defer qconfig.close()
  let server = @quic.UdpServer::bind(
    host=config.host,
    port=config.port.to_int(),
  ) catch {
    _ => raise StartError("cannot bind UDP \{config.host}:\{config.port}")
  }
  // Every return path releases the UDP port, including the drain deadline's
  // process exit: once cancelled, this server is gone.
  defer server.close()
  // The drain deadline of the server dimension applies to the HTTP/3 loop too.
  // If a QUIC operation blocks, it is the only bound left.
  with_drain_deadline(config, async fn() {
    h3_serve_loop(app, server, qconfig, config.max_connections) catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
}

///|
/// The UDP receive loop: route datagrams to QUIC connections, run their
/// timers, and serve the HTTP/3 streams. `run_h3` owns the socket and wraps
/// this loop in the drain deadline.
async fn h3_serve_loop(
  app : @web.App,
  server : @quic.UdpServer,
  qconfig : @quic.Config,
  max_connections : Int32,
) -> Unit {
  // One owner per connection. An Initial retransmission also needs the
  // original destination ID, but its alias must not run a second timer.
  let active : Map[String, H3Connection] = Map([])
  let initials : Map[String, H3Connection] = Map([])
  defer (for state in active.values() {
    state.conn.close()
  })
  let mut received = 0
  for ;; {
    let (packet, peer) = server.recv_raw() catch {
      _ => {
        @async.sleep(5)
        continue
      }
    }
    if packet.length() == 0 || received >= 32 {
      // Run timers and yield even if another connection keeps UDP busy.
      h3_tick(active, initials, server)
      received = 0
      if packet.length() == 0 {
        @async.sleep(5)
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
            if active.length() >= max_connections {
              continue
            }
            let scid = @quic.random_cid(8)
            let server_key = @util.hex(scid)
            if active.contains(server_key) {
              continue
            }
            // No Retry was issued, so quiche must not advertise a Retry ID.
            let conn = @quic.Conn::accept_raw(
              qconfig,
              scid~,
              odcid=b"",
              server,
              peer,
            ) catch {
              _ => continue
            }
            let fresh : H3Connection = {
              conn,
              pending: Map([]),
              peer,
              initial_key,
              server_key,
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
    serve_ready(app, state) catch {
      _ => ()
    }
    drain_udp(state.conn, server, state.peer)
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
  state.conn.close()
}

///|
fn h3_tick(
  active : Map[String, H3Connection],
  initials : Map[String, H3Connection],
  server : @quic.UdpServer,
) -> Unit {
  let expired = []
  for state in active.values() {
    if state.conn.timeout_nanos() is Some(0L) {
      state.conn.on_timeout()
      drain_udp(state.conn, server, state.peer)
    }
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
  pending : Map[Int64, PendingRequest]
  mut peer : Bytes
  initial_key : String
  server_key : String
}

///|
/// A request whose body is still arriving.
priv struct PendingRequest {
  /// Whether the matched route reads its body incrementally. The QUIC binding
  /// has no incremental read, so the driver refuses such a route.
  streaming : Bool
  headers : Array[(String, String)]
  body : @buffer.Buffer
  /// The matched route's body cap (or the server default).
  cap : Int64
  /// Set when the accumulated body exceeded `cap`; the request is answered
  /// 413 when it finishes.
  mut overflow : Bool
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
/// Write every queued QUIC packet for `conn` to the peer.
fn drain_udp(conn : @quic.Conn, server : @quic.UdpServer, peer : Bytes) -> Unit {
  let out = Bytes::from_array(FixedArray::make(65535, b'\x00'))
  for ;; {
    match conn.send_packet(out) {
      None => return
      Some(n) => server.send_raw(out[:n], peer)
    }
  }
}

///|
/// Serve each request the HTTP/3 layer reports.
async fn serve_ready(app : @web.App, state : H3Connection) -> Unit {
  for ;; {
    let event = state.conn.next_event() catch { _ => return }
    match event {
      None => break
      Some(@quic.Event::Headers(stream_id~, headers~)) =>
        state.pending[stream_id] = {
          headers,
          body: @buffer.Buffer(),
          cap: h3_body_cap(app, headers),
          overflow: false,
          streaming: h3_is_streaming(app, headers),
        }
      Some(@quic.Event::Data(stream_id~)) =>
        match state.pending.get(stream_id) {
          Some(p) =>
            match state.conn.read_body(stream_id) {
              Some(chunk) =>
                // Bound the buffered body by the matched route's cap; the
                // excess is discarded and the request answered 413.
                if p.body.length().to_int64() + chunk.length().to_int64() >
                  p.cap {
                  p.overflow = true
                } else if !p.overflow {
                  p.body.write_bytesview(chunk)
                }
              None => ()
            }
          None => ()
        }
      Some(@quic.Event::Finished(stream_id~)) =>
        match state.pending.get(stream_id) {
          Some(p) => {
            let overflow = p.overflow
            let streaming = p.streaming
            let assembled = if overflow {
              None
            } else {
              to_web_request(p.headers, p.body.to_bytes())
            }
            state.pending.remove(stream_id)
            if streaming {
              // `streaming=true` asks for an incremental body; the QUIC
              // binding reads whole streams, so buffering silently would be
              // a different contract than HTTP/1.x honours. Refuse it.
              state.conn.send_response(
                stream_id,
                [(":status", "501")],
                fin=true,
              ) catch {
                _ => ()
              }
            } else if overflow {
              state.conn.send_response(
                stream_id,
                [(":status", "413")],
                fin=true,
              ) catch {
                _ => ()
              }
            } else {
              match assembled {
                None =>
                  state.conn.send_response(
                    stream_id,
                    [(":status", "400")],
                    fin=true,
                  ) catch {
                    _ => ()
                  }
                Some(request) => {
                  let response = dispatch_h3(app, request)
                  match response.take_upgrade() {
                    Some(_) =>
                      state.conn.send_response(
                        stream_id,
                        [(":status", "501")],
                        fin=true,
                      ) catch {
                        _ => ()
                      }
                    None => {
                      let (headers, status) = h3_response_head(response)
                      if response.is_streaming() {
                        // A HEAD (or a bodyless status) describes the body a
                        // GET would return; it must not run the producer, and
                        // the stream ends with the head.
                        if !should_run_producer(
                            request.verb(),
                            response.inner().status(),
                          ) {
                          state.conn.send_response(stream_id, headers, fin=true) catch {
                            _ => ()
                          }
                        } else {
                          state.conn.send_response(
                            stream_id,
                            headers,
                            fin=false,
                          ) catch {
                            _ => ()
                          }
                          let sink = H3Sink::new(state.conn, stream_id)
                          // A producer that raises mid-body leaves the
                          // response incomplete. Do not send the FIN: FIN
                          // would tell the client the truncated body is
                          // complete. Leaving the stream open marks it short.
                          let mut ok = true
                          match response.take_stream() {
                            Some(produce) =>
                              produce(sink) catch {
                                _ => ok = false
                              }
                            None => ()
                          }
                          if ok {
                            sink.finish()
                          }
                        }
                      } else {
                        let payload = response.inner().wire_body(request.verb())
                        state.conn.send_response(
                          stream_id,
                          headers,
                          fin=payload.length() == 0,
                        ) catch {
                          _ => ()
                        }
                        if payload.length() > 0 {
                          state.conn.send_body(stream_id, payload, fin=true) catch {
                            _ => ()
                          }
                        }
                      }
                      ignore(status)
                    }
                  }
                }
              }
            }
          }
          None => ()
        }
      Some(@quic.Event::Reset(stream_id~)) => state.pending.remove(stream_id)
      Some(@quic.Event::Goaway(_)) => return
    }
  }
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
    ),
  )
}

///|
/// The body cap for a request, from the matched route (or the server default).
fn h3_body_cap(app : @web.App, headers : Array[(String, String)]) -> Int64 {
  match to_web_request(headers, b"") {
    Some(request) =>
      match app.lookup(request).body_limit() {
        Some(n) => n
        None => default_body_limit
      }
    None => default_body_limit
  }
}

///|
/// Dispatch a completed HTTP/3 request.
async fn dispatch_h3(app : @web.App, request : @web.Request) -> @web.Response {
  app.handle(request)
}

///|
/// The response head for HTTP/3: `:status` first, connection-specific fields
/// dropped, cookies as `set-cookie`, and no `content-length` on a bodyless
/// status (RFC 9114 §4, RFC 9110 §8.6).
fn h3_response_head(
  response : @web.Response,
) -> (Array[(String, String)], Int32) {
  let status = response.inner().status().code
  let headers : Array[(String, String)] = [(":status", status.to_string())]
  response
  .inner()
  .headers()
  .each(fn(name, value) {
    let lower = @util.to_lower(name)
    match lower {
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "upgrade" => ()
      _ =>
        if !response.inner().status().allows_body() && lower == "content-length" {
          ()
        } else {
          headers.push((lower, value))
        }
    }
  })
  for cookie in response.cookies() {
    headers.push(("set-cookie", cookie))
  }
  // A sized stream declares its length in the response, not in a header. The
  // driver synthesizes the field here, so the head and the body cannot
  // disagree. An existing field wins, so there is never more than one.
  match response.stream_length() {
    Some(n) =>
      if response.inner().status().allows_body() &&
        !h3_has_content_length(headers) {
        headers.push(("content-length", n.to_string()))
      }
    None => ()
  }
  // Date is a MUST for non-1xx responses (RFC 9110 §6.6.1); the HTTP/1.x
  // serializer adds it, HTTP/3 builds its own field list.
  let mut has_date = false
  for h in headers {
    if h.0 == "date" {
      has_date = true
    }
  }
  if !has_date {
    match @http.date_header(status) {
      Some(value) => headers.push(("date", value))
      None => ()
    }
  }
  (headers, status)
}

///|
/// Whether the header list already carries a `content-length`.
fn h3_is_streaming(app : @web.App, headers : Array[(String, String)]) -> Bool {
  match to_web_request(headers, b"") {
    Some(request) => app.lookup(request).is_streaming()
    None => false
  }
}

///|
/// Whether the header list already carries a `content-length`.
fn h3_has_content_length(headers : Array[(String, String)]) -> Bool {
  for h in headers {
    if h.0 == "content-length" {
      return true
    }
  }
  false
}

///|
/// A `BodySink` over an HTTP/3 stream.
struct H3Sink {
  conn : @quic.Conn
  stream_id : Int64
  mut ended : Bool
}

///|
fn H3Sink::new(conn : @quic.Conn, stream_id : Int64) -> H3Sink {
  { conn, stream_id, ended: false, }
}

///|
fn H3Sink::finish(self : H3Sink) -> Unit {
  if self.ended {
    return
  }
  self.ended = true
  self.conn.send_body(self.stream_id, b"", fin=true) catch {
    _ => ()
  }
}

///|
pub impl @web.BodySink for H3Sink with fn write(self, data) {
  if self.ended || data.length() == 0 {
    return
  }
  self.conn.send_body(self.stream_id, data, fin=false) catch {
    _ => ()
  }
}

///|
pub impl @web.BodySink for H3Sink with fn end(self) {
  self.finish()
}
