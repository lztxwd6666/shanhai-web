///|
/// The HTTP/2 connection driver: the bridge from the `http2` state machine to
/// the same `App` that serves HTTP/1.x.
///
/// One task per connection, sequential within a stream. The protocol allows
/// multiplexing, and the state machine accepts interleaved frames, but the App's
/// handler contract is `async (Request) -> Response`, so a response is produced
/// and sent before the next request on that connection is dispatched. That is
/// still useful — a browser reuses one connection, header compression applies,
/// and concurrency is bounded by the number of connections — and it keeps the
/// framework free of a second execution model. Streams whose request head
/// arrives while a response is being produced are buffered by the state machine
/// and handled next, in frame order.

///|
/// Run one HTTP/2 connection until the peer closes or the protocol fails.
pub async fn serve_h2(app : @web.App, transport : &Transport) -> Unit {
  serve_h2_with_prefix(app, transport, b"")
}

///|
/// Run one HTTP/2 connection, starting with bytes already read during sniffing.
pub async fn serve_h2_with_prefix(
  app : @web.App,
  transport : &Transport,
  prefix : Bytes,
) -> Unit {
  let conn = @http2.Http2Conn::new()
  if prefix.length() > 0 {
    conn.feed(prefix)
  }
  // The server's SETTINGS must go first, before anything the peer sends is
  // acted on.
  transport.write_all(@http2.server_settings_frame()) catch {
    _ => return
  }
  // One writer for the whole connection: a frame sequence must not interleave
  // with another stream's, so each task takes the lock for its own response.
  let write_lock = @async.Mutex::Mutex()
  // Tasks are tracked so the loop waits for them on shutdown and a connection
  // error does not leave handlers running against a dead socket.
  @async.with_task_group(group => {
    for ;; {
      let event = conn.next() catch {
        @http2.Http2Error::Connection(code, _msg) => {
          // A connection error ends the connection with GOAWAY; the peer needs
          // the code to know why, and the last stream id tells it what was
          // processed.
          lock_write(
            write_lock,
            transport,
            @http2.goaway_frame(conn.last_stream_id(), code),
          )
          return
        }
        @http2.Http2Error::Stream(stream_id, code, _msg) => {
          lock_write(
            write_lock,
            transport,
            @http2.rst_stream_frame(stream_id, code),
          )
          continue
        }
      }
      if conn.take_settings_to_ack() {
        lock_write(write_lock, transport, @http2.settings_ack_frame())
      }
      match event {
        None =>
          // A frame that produces no event (SETTINGS, PRIORITY, an unknown
          // extension) has already been consumed. If more frames are buffered,
          // parse them before reading: otherwise a client that sends SETTINGS
          // and HEADERS in one segment stalls until it sends more bytes.
          if conn.buffered() > 0 {
            continue
          } else {
            let chunk = transport.read_some(max_len=16384) catch { _ => return }
            match chunk {
              None => return
              Some(data) =>
                if data.length() == 0 {
                  return
                } else {
                  conn.feed(data)
                }
            }
          }
        Some(@http2.Event::Headers(req)) => {
          let body = read_request_body(conn, transport, req)
          // Acknowledge the body's flow-control window so a client that sends a
          // large upload is not stalled after the first 64 KiB.
          if body.length() > 0 {
            conn.consume_received(body.length())
            let update = @buffer.Buffer()
            update.write_bytesview(@http2.window_update_frame(0, body.length()))
            update.write_bytesview(
              @http2.window_update_frame(req.stream_id, body.length()),
            )
            lock_write(write_lock, transport, update.to_bytes())
          }
          let frame_size = conn.max_frame_size()
          // Dispatch in its own task: a slow handler must not delay another
          // stream's response. Only the frame bytes are produced off the loop;
          // the write is serialized by the lock.
          group.spawn_bg(no_wait=false, () => {
            let response = dispatch(app, req, body)
            let frames = @http2.encode_response(
              req.stream_id,
              response.0,
              response.1,
              response.2,
              max_frame_size=frame_size,
            )
            lock_write(write_lock, transport, frames)
          })
        }
        Some(@http2.Event::Ping(payload)) =>
          lock_write(write_lock, transport, @http2.ping_ack_frame(payload))
        Some(@http2.Event::SettingsAck) => ()
        Some(@http2.Event::WindowUpdate(..)) => ()
        Some(@http2.Event::Data(..)) => ()
        Some(@http2.Event::Reset(..)) => ()
        Some(@http2.Event::Goaway(..)) => return
      }
    }
  })
}

///|
/// Assemble a request body from the event stream. Called only by the reader, so
/// it sees every DATA frame in order even while other handlers run.
async fn read_request_body(
  conn : @http2.Http2Conn,
  transport : &Transport,
  req : @http2.StreamRequest,
) -> Bytes {
  if !req.has_body {
    return b""
  }
  let out = @buffer.Buffer()
  let mut done = false
  while !done {
    let next_event = conn.next() catch { _ => return out.to_bytes() }
    match next_event {
      None => {
        let chunk = transport.read_some(max_len=16384) catch {
          _ => return out.to_bytes()
        }
        match chunk {
          None => return out.to_bytes()
          Some(data) => conn.feed(data)
        }
      }
      Some(@http2.Event::Data(data~, end~, ..)) => {
        out.write_bytesview(data)
        if end {
          done = true
        }
      }
      Some(@http2.Event::Reset(..)) | Some(@http2.Event::Goaway(..)) =>
        done = true
      Some(@http2.Event::Ping(payload)) =>
        transport.write_all(@http2.ping_ack_frame(payload)) catch {
          _ => ()
        }
      Some(@http2.Event::SettingsAck) => ()
      Some(@http2.Event::WindowUpdate(..)) => ()
      Some(@http2.Event::Headers(_)) => done = true
    }
  }
  out.to_bytes()
}

///|
/// Write one frame sequence under the connection lock.
///
/// `acquire`/`release` are cancellation-safe, and a truncated frame sequence
/// would desync the peer, so the write holds the lock while it copies the bytes
/// to the transport.
async fn lock_write(
  lock : @async.Mutex,
  transport : &Transport,
  frames : Bytes,
) -> Unit {
  lock.acquire()
  transport.write_all(frames) catch {
    _ => ()
  }
  lock.release()
}

///|
/// Turn an HTTP/2 request into the framework's request, dispatch it, and turn
/// the response into the `(status, headers, body)` the sender expects.
async fn dispatch(
  app : @web.App,
  req : @http2.StreamRequest,
  body : Bytes,
) -> (Int32, Array[@http2.Field], Bytes) {
  let headers = @http.Headers::new()
  for field in req.headers {
    headers.add(field.name, field.value)
  }
  // HTTP/2 carries the authority as `:authority`; the framework and guards look
  // at `Host`, so it is normalized here once rather than in every handler.
  match req.authority {
    Some(authority) =>
      if !headers.contains("host") {
        headers.add("Host", authority)
      }
    None => ()
  }
  let verb = @http.Method::parse(req.verb).unwrap_or(@http.Method::Get)
  let inner = @http.Request::new(
    verb~,
    target=req.target,
    version=@http.Http11,
    headers~,
    body~,
  )
  ignore(body)
  let web_req = @web.Request::new(inner, [])
  let response = app.handle(web_req)
  let status = response.inner().status().code
  // RFC 9113 §8.2.2 forbids connection-specific fields on the wire: HTTP/2 owns
  // connection management, and a `Connection`/`Keep-Alive`/`Transfer-Encoding`
  // field is a connection error. A handler that set one through the generic
  // HTTP/1.x response API must not break the stream, so they are dropped here.
  let fields = []
  response
  .inner()
  .headers()
  .each(fn(name, value) {
    if is_connection_specific(name) {
      return
    }
    fields.push(@http2.Field::{ name, value, })
  })
  let cookies = response.cookies()
  for cookie in cookies {
    fields.push(@http2.Field::{ name: "set-cookie", value: cookie, })
  }
  // Date is a MUST for non-1xx responses (RFC 9110 §6.6.1). The HTTP/1.x
  // serializer adds it; HTTP/2 has its own field list, so it is added here.
  let mut has_date = false
  for f in fields {
    if @util.eq_ignore_case(f.name, "date") {
      has_date = true
    }
  }
  if status_takes_date(status) && !has_date {
    fields.push(@http2.Field::{ name: "date", value: current_date_value(), })
  }
  // One rule for what belongs in a DATA frame: a HEAD request and a bodyless
  // status produce none (RFC 9113 §8.1; RFC 9110 §15.3.5, §15.4.5). Using the
  // shared `wire_body` keeps this driver and the HTTP/1.x one in agreement.
  let body = response.inner().wire_body(verb)
  // A bodyless status must not advertise a length either. The HTTP/1.x
  // serializer omits it; HTTP/2 has its own field list, so drop it here.
  let fields = if response.inner().status().allows_body() {
    fields
  } else {
    let kept = []
    for f in fields {
      if !@util.eq_ignore_case(f.name, "content-length") {
        kept.push(f)
      }
    }
    kept
  }
  (status, fields, body)
}

///|
/// Whether a field is connection-specific and therefore illegal in HTTP/2
/// (RFC 9113 §8.2.2 / RFC 9110 §7.6.1).
fn is_connection_specific(name : String) -> Bool {
  @util.eq_ignore_case(name, "connection") ||
  @util.eq_ignore_case(name, "keep-alive") ||
  @util.eq_ignore_case(name, "proxy-connection") ||
  @util.eq_ignore_case(name, "transfer-encoding") ||
  @util.eq_ignore_case(name, "upgrade")
}
