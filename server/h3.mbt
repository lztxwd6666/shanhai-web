///|
/// The HTTP/3 server driver.
///
/// One UDP socket serves many QUIC connections. Each incoming datagram is routed
/// to a connection by its destination connection id; a datagram for an unknown
/// connection starts a new one. Inside a connection, the HTTP/3 layer (quiche)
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
  if !@quic.available() {
    raise StartError(
      "HTTP/3 requires libquiche (set SHANHAI_QUICHE_LIB or install it)",
    )
  }
  app.check() catch {
    _ =>
      raise StartError(
        "invalid route patterns: " + app.invalid_patterns().join(", "),
      )
  }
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
  let server = @quic.UdpServer::bind(
    host=config.host,
    port=config.port.to_int(),
  ) catch {
    _ => raise StartError("cannot bind UDP \{config.host}:\{config.port}")
  }
  let local_host = config.host
  let local_port = server.port()
  // Connections keyed by the server-chosen connection id.
  let conns : Map[String, H3Connection] = Map([])
  // The peer address per connection, for timer-driven sends when no datagram
  // is arriving to tell us where to reply.
  let peers : Map[String, (String, Int32)] = Map([])
  for ;; {
    let (packet, peer_host, peer_port) = server.recv() catch { _ => continue }
    if packet.length() == 0 {
      // Nothing waiting: run every connection's timers, drain their output, and
      // yield so the runtime can do other work. This is what keeps a
      // single-threaded event loop from blocking on recvfrom.
      for key in conns.keys() {
        match conns.get(key) {
          Some(state) => {
            // Fire the timer only when it is due; an unconditional on_timeout
            // would retransmit on every idle tick.
            match state.conn.timeout_nanos() {
              Some(0L) => state.conn.on_timeout()
              _ => ()
            }
            match peers.get(key) {
              Some(pair) => {
                let (host, port) = pair
                drain_udp(state.conn, server, host, port)
              }
              None => ()
            }
          }
          None => ()
        }
      }
      @async.sleep(5)
      continue
    }
    // The client's destination connection id is the first 8 bytes after a QUIC
    // long-header byte; keying on it lets a retransmitted Initial reach the same
    // connection. A short packet (no room for an id) is keyed by peer address.
    // QUIC long header: first byte, version (4), DCID len (1), DCID, SCID len,
    // SCID. The DCID length is not fixed, so it must be read, not assumed.
    let dcid = parse_dcid(packet)
    let key = match dcid {
      Some(id) => @util.hex(id)
      None => peer_host + ":" + peer_port.to_string()
    }
    let state = match conns.get(key) {
      Some(c) => c
      None => {
        // A new connection: a server-chosen scid (random) and the client's
        // original dcid.
        let scid = @quic.random_cid(8)
        let odcid = match dcid {
          Some(id) => id
          None => b""
        }
        let quic_conn = @quic.Conn::accept(
          qconfig,
          scid~,
          odcid~,
          local_host~,
          local_port~,
          peer_host~,
          peer_port~,
        ) catch {
          _ => continue
        }
        let fresh : H3Connection = { conn: quic_conn, pending: Map([]), }
        conns[key] = fresh
        fresh
      }
    }
    state.conn.feed(packet, local_host~, local_port~, peer_host~, peer_port~) catch {
      _ => continue
    }
    if state.conn.is_established() && !state.conn.h3_ready() {
      state.conn.enable_h3() catch {
        _ => ()
      }
    }
    serve_ready(app, state) catch {
      _ => ()
    }
    drain_udp(state.conn, server, peer_host, peer_port)
  }
}

///|
/// A QUIC connection plus the requests whose bodies are still arriving.
priv struct H3Connection {
  conn : @quic.Conn
  pending : Map[Int64, PendingRequest]
}

///|
/// A request whose body is still arriving.
priv struct PendingRequest {
  headers : Array[(String, String)]
  body : @buffer.Buffer
}

///|
/// The destination connection id of a QUIC long-header packet, or `None` for a
/// short-header or malformed packet.
fn parse_dcid(packet : Bytes) -> Bytes? {
  if packet.length() < 6 {
    return None
  }
  // A long header has the high bit set in the first byte.
  if (packet[0].to_int() & 0x80) == 0 {
    return None
  }
  let dcid_len = packet[5].to_int()
  if dcid_len <= 0 || 6 + dcid_len > packet.length() {
    return None
  }
  Some(packet[6:6 + dcid_len].to_owned())
}

///|
/// Write every queued QUIC packet for `conn` to the peer.
fn drain_udp(
  conn : @quic.Conn,
  server : @quic.UdpServer,
  peer_host : String,
  peer_port : Int32,
) -> Unit {
  let out = Bytes::from_array(FixedArray::make(65535, b'\x00'))
  for ;; {
    match conn.send_packet(out) {
      None => return
      Some(n) =>
        server.send(out[:n], host=peer_host, port=peer_port) catch {
          _ => ()
        }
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
        state.pending[stream_id] = { headers, body: @buffer.Buffer(), }
      Some(@quic.Event::Data(stream_id~)) =>
        match state.pending.get(stream_id) {
          Some(p) =>
            match state.conn.read_body(stream_id) {
              Some(chunk) => p.body.write_bytesview(chunk)
              None => ()
            }
          None => ()
        }
      Some(@quic.Event::Finished(stream_id~)) =>
        match state.pending.get(stream_id) {
          Some(p) => {
            let assembled = to_web_request(p.headers, p.body.to_bytes())
            state.pending.remove(stream_id)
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
                state.conn.send_response(
                  stream_id,
                  response.0,
                  fin=response.2.length() == 0,
                ) catch {
                  _ => ()
                }
                if response.2.length() > 0 {
                  state.conn.send_body(stream_id, response.2, fin=true) catch {
                    _ => ()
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
      _ => if !name.has_prefix(":") { http_headers.add(name, value) }
    }
  }
  if verb.length() == 0 || target.length() == 0 || scheme.length() == 0 {
    return None
  }
  match authority {
    Some(a) => if !http_headers.contains("host") { http_headers.add("Host", a) }
    None => ()
  }
  let parsed_verb = @http.Method::parse(verb).unwrap_or(@http.Method::Get)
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
/// Dispatch a completed HTTP/3 request and shape the response.
async fn dispatch_h3(
  app : @web.App,
  request : @web.Request,
) -> (Array[(String, String)], Int32, Bytes) {
  let response = app.handle(request)
  let status = response.inner().status().code
  let headers : Array[(String, String)] = [(":status", status.to_string())]
  for f in response.inner().headers().fields {
    let (name, value) = f
    let lower = @util.to_lower(name)
    match lower {
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "upgrade" => ()
      _ => headers.push((lower, value))
    }
  }
  for cookie in response.cookies() {
    headers.push(("set-cookie", cookie))
  }
  let payload = response.inner().body().bytes_of()
  (headers, status, payload)
}
