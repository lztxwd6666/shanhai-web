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
/// arrives while another request's body is being read are queued and handled
/// next, in frame order; their interleaved DATA is held (bounded) until then.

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
  idle_timeout_ms~ : Int32 = 15_000,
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
  // Control frames (SETTINGS/PING ACKs, GOAWAY, RST_STREAM) take the same lock
  // on purpose: sending them on a second path could interleave their bytes into
  // a DATA frame sequence and desync the peer. Replies to a control frame only
  // need to be prompt, not lock-free.
  let write_lock = @async.Mutex::Mutex()
  // Response writers wait on this when the peer's flow-control window is
  // exhausted; the reader broadcasts when a WINDOW_UPDATE arrives.
  let window_cond = @async.Cond::Cond()
  // Tasks are tracked so the loop waits for them on shutdown and a connection
  // error does not leave handlers running against a dead socket.
  @async.with_task_group(group => {
    // Bodies and request heads for streams the reader is not currently
    // assembling; see `h2_demux.mbt` for why they cannot be dropped.
    let demux = Demux::new()
    // A response writer that is waiting for a flow-control window must wake
    // when the connection ends, or the group would wait for it forever.
    defer {
      conn.mark_closed()
      window_cond.broadcast()
    }
    for ;; {
      // Serve queued request heads first: they arrived while another stream's
      // body was being read and must run in frame order.
      if demux.heads.length() > 0 {
        let next = demux.heads.remove(0)
        serve_h2_request(
          app, conn, transport, group, demux, window_cond, write_lock, next,
        )
        continue
      }
      // `next()` returns `None` both when it consumed a frame that produces no
      // event (SETTINGS, PRIORITY, an unknown extension) and when the buffered
      // bytes are only part of one. Only the first case may loop without
      // reading: otherwise a partial frame at the end of a read makes the
      // driver spin at 100% CPU. A consumed byte is the progress signal.
      let buffered_before = conn.buffered()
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
          // extension) has already been consumed. If it consumed bytes, parse
          // what is still buffered before reading, so a client that sends
          // SETTINGS and HEADERS in one segment is served without another
          // round trip. If it consumed nothing, the buffer holds a partial
          // frame and more bytes are required.
          if conn.buffered() < buffered_before {
            continue
          } else {
            // An idle H2 connection used to wait forever: with no read
            // deadline a peer that opened the connection and then said
            // nothing held a slot for the life of the process, and a shutdown
            // that waits for in-flight work waited for it too. The same
            // `idle_timeout_ms` HTTP/1.x uses closes it.
            let chunk = @async.with_timeout_opt(idle_timeout_ms, async fn() {
              transport.read_some(max_len=16384)
            }) catch {
              _ => return
            }
            let chunk = match chunk {
              Some(c) => c
              // Timed out: the peer is idle, close quietly.
              None => return
            }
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
        Some(@http2.Event::Headers(req)) =>
          serve_h2_request(
            app, conn, transport, group, demux, window_cond, write_lock, req,
          )
        Some(@http2.Event::Ping(payload)) =>
          lock_write(write_lock, transport, @http2.ping_ack_frame(payload))
        Some(@http2.Event::SettingsAck) => ()
        Some(@http2.Event::WindowUpdate(..)) => window_cond.broadcast()
        Some(@http2.Event::Data(stream_id=id, data~, end~)) =>
          // The head of this stream has not been served yet (its head is queued
          // or the state machine would have rejected the frame), so hold the
          // body until its request runs. Dropping it would lose it.
          demux.hold(id, data, end, default_body_limit)
        Some(@http2.Event::Reset(stream_id=id, ..)) =>
          ignore(demux.bodies.remove_and_get(id))
        Some(@http2.Event::Goaway(..)) => return
      }
    }
  })
}

///|
/// Handle one request head on an HTTP/2 connection: match the route, read
/// the body (demultiplexing other streams' frames), and dispatch.
async fn serve_h2_request(
  app : @web.App,
  conn : @http2.Http2Conn,
  transport : &Transport,
  group : @async.TaskGroup,
  demux : Demux,
  window_cond : @async.Cond,
  write_lock : @async.Mutex,
  req : @http2.StreamRequest,
) -> Unit {
  // Resolve the route before reading the body so the matched
  // `body_limit` applies, as it does on HTTP/1.x. A `:method` that is
  // not a valid token is malformed: coercing it to GET would let it
  // reach a GET route under a method the client never sent.
  let headers = request_headers(req)
  let verb = match @http.Method::parse(req.verb) {
    Some(v) => v
    None => {
      // Drain the (bounded) body so the stream can be released, then
      // answer 400 instead of dispatching a GET.
      ignore(
        read_request_body(
          conn, transport, req, demux, window_cond, write_lock, default_body_limit,
        ),
      )
      lock_write(
        write_lock,
        transport,
        @http2.encode_response(
          req.stream_id,
          400,
          [],
          @utf8.encode("bad request"),
          max_frame_size=conn.max_frame_size(),
        ),
      )
      conn.finish_stream(req.stream_id)
      return
    }
  }
  let probe = @web.Request::new(
    @http.Request::new(
      verb~,
      target=req.target,
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  let resolved = app.lookup(probe)
  let cap = match resolved.body_limit() {
    Some(n) => n
    None => default_body_limit
  }
  if resolved.is_streaming() {
    // The handler reads the body incrementally, so it runs *now*, on the
    // reader task, not in a spawn: the payload pulls DATA frames from the
    // connection, and only one task may do that. The response still goes out
    // in a task so this connection keeps reading WINDOW_UPDATE while the
    // handler produces.
    let body = H2Body::new()
    // A body that arrived before its head was served is waiting in the demux.
    match demux.take(req.stream_id) {
      Some(buffered) =>
        if buffered.overflow {
          body.overflow = true
        } else {
          body.queue.write_bytesview(buffered.buf.to_bytes())
          body.ended = buffered.ended
        }
      None => ()
    }
    let h2_req = @http.Request::new(
      verb~,
      target=req.target,
      version=@http.Http11,
      headers~,
      body=b"",
    )
    let web_req = @web.Request::new(h2_req, []).with_payload(
      h2_payload(conn, transport, req.stream_id, demux, window_cond, body, cap),
    )
    let response = app.handle_resolved(web_req, resolved)
    let frame_size = conn.max_frame_size()
    group.spawn_bg(no_wait=false, () => {
      write_h2_response(
        conn,
        transport,
        write_lock,
        window_cond,
        req.stream_id,
        verb,
        response,
        frame_size,
      )
    })
    return
  }
  match
    read_request_body(conn, transport, req, demux, window_cond, write_lock, cap) {
    None => {
      // Over the route's cap. Answer 413 like HTTP/1.x and HTTP/3,
      // instead of only resetting the stream (which told the client
      // nothing). Write the response, then reset to stop the rest of
      // the body: RFC 9113 §8.1 permits a response before the request
      // is complete; NO_ERROR is the code for "done, stop sending".
      lock_write(
        write_lock,
        transport,
        @http2.encode_response(
          req.stream_id,
          413,
          [],
          @utf8.encode("payload too large"),
          max_frame_size=conn.max_frame_size(),
        ),
      )
      lock_write(
        write_lock,
        transport,
        @http2.rst_stream_frame(req.stream_id, @http2.error_no_error()),
      )
      conn.finish_stream(req.stream_id)
    }
    Some(body) => {
      let frame_size = conn.max_frame_size()
      // Dispatch in its own task: a slow handler must not delay another
      // stream's response. Only the frame bytes are produced off the loop;
      // the write is serialized by the lock.
      group.spawn_bg(no_wait=false, () => {
        let response = dispatch(app, req, body)
        write_h2_response(
          conn,
          transport,
          write_lock,
          window_cond,
          req.stream_id,
          verb,
          response,
          frame_size,
        )
      })
    }
  }
}

///|
/// Write one dispatched response on `stream_id`: HEADERS, then either the
/// producer's DATA frames or the buffered body, respecting flow control.
async fn write_h2_response(
  conn : @http2.Http2Conn,
  transport : &Transport,
  write_lock : @async.Mutex,
  window_cond : @async.Cond,
  stream_id : Int32,
  verb : @http.Method,
  response : @web.Response,
  frame_size : Int32,
) -> Unit {
  // HTTP/2 has no Upgrade dance; a 101 would be invalid.
  match response.take_upgrade() {
    Some(_) => {
      lock_write(
        write_lock,
        transport,
        @http2.encode_response(
          stream_id,
          501,
          [],
          @utf8.encode("upgrade is not supported over HTTP/2"),
          max_frame_size=frame_size,
        ),
      )
      conn.finish_stream(stream_id)
      return
    }
    None => ()
  }
  let (status, fields) = response_head(response)
  if response.is_streaming() {
    // SSE and chunked downloads: head, then one DATA frame per
    // write (flow-controlled by H2Sink), then END_STREAM.
    lock_write(
      write_lock,
      transport,
      @http2.encode_headers(stream_id, status, fields, end_stream=false),
    )
    let sink = H2Sink::new(
      stream_id, conn, transport, write_lock, window_cond, frame_size,
    )
    match response.take_stream() {
      Some(produce) =>
        // A producer that raises mid-body leaves the response
        // incomplete. Reset the stream instead of ending it:
        // END_STREAM would tell the client the truncated body is
        // complete. RST_STREAM (INTERNAL_ERROR) is the signal.
        produce(sink) catch {
          _ => {
            lock_write(
              write_lock,
              transport,
              @http2.rst_stream_frame(stream_id, @http2.error_internal()),
            )
            conn.finish_stream(stream_id)
            return
          }
        }
      None => ()
    }
    sink.finish()
    conn.finish_stream(stream_id)
  } else {
    let body_bytes = response.inner().wire_body(verb)
    // Headers first, without END_STREAM when a body follows.
    lock_write(
      write_lock,
      transport,
      @http2.encode_headers(
        stream_id,
        status,
        fields,
        end_stream=body_bytes.length() == 0,
      ),
    )
    if body_bytes.length() > 0 {
      // Respect the peer's flow-control window (RFC 9113 §6.9):
      // send at most the credit it has granted, and wait for
      // WINDOW_UPDATE when it is zero.
      let mut offset = 0
      while offset < body_bytes.length() {
        let credit = conn.send_credit(stream_id)
        if credit <= 0 {
          if conn.is_closed() {
            return
          }
          let _ = @async.with_timeout_opt(1000, async fn() {
            window_cond.wait()
          })
          if conn.is_closed() {
            return
          }
          continue
        }
        let remaining = body_bytes.length() - offset
        let chunk = if credit < remaining { credit } else { remaining }
        let take = if chunk < frame_size { chunk } else { frame_size }
        let last = offset + take == body_bytes.length()
        lock_write(
          write_lock,
          transport,
          @http2.encode_data(
            stream_id,
            body_bytes[offset:offset + take],
            end_stream=last,
          ),
        )
        conn.consume_send(stream_id, take)
        offset = offset + take
      }
    }
    // Both sides are done: drop the stream so it stops counting
    // against the concurrency limit.
    conn.finish_stream(stream_id)
  }
}

///|
/// Assemble a request body from the event stream. Called only by the reader, so
/// it sees every DATA frame in order even while other handlers run.
///
/// HTTP/2 multiplexes: DATA and HEADERS for any stream may arrive between the
/// frames that belong to this body. A DATA frame is appended only when its
/// `stream_id` matches; another stream's DATA is held (`Demux::hold`) until
/// that request is assembled, and another stream's HEADERS is queued. Only this
/// request's END_STREAM ends the body. Dropping either would lose a request;
/// appending them here would merge two requests.
async fn read_request_body(
  conn : @http2.Http2Conn,
  transport : &Transport,
  req : @http2.StreamRequest,
  demux : Demux,
  window_cond : @async.Cond,
  write_lock : @async.Mutex,
  limit : Int64,
) -> Bytes? {
  if !req.has_body {
    return Some(b"")
  }
  let out = @buffer.Buffer()
  let mut too_large = false
  let mut done = false
  // A body that arrived before its head was served (interleaved with an
  // earlier request) is waiting in the demux; seed this body with it.
  match demux.take(req.stream_id) {
    Some(buffered) =>
      if buffered.overflow {
        too_large = true
        done = true
      } else {
        out.write_bytesview(buffered.buf.to_bytes())
        if buffered.ended {
          done = true
        }
      }
    None => ()
  }
  while !done {
    let next_event = conn.next() catch { _ => return Some(out.to_bytes()) }
    match next_event {
      None => {
        let chunk = transport.read_some(max_len=16384) catch {
          _ => return Some(out.to_bytes())
        }
        match chunk {
          None => return Some(out.to_bytes())
          Some(data) => conn.feed(data)
        }
      }
      Some(@http2.Event::Data(stream_id=id, data~, end~)) => {
        if id != req.stream_id {
          // Another stream's body. Hold it (bounded) until its head is served.
          demux.hold(id, data, end, limit)
          continue
        }
        out.write_bytesview(data)
        // Replenish both windows as each DATA frame is consumed. Waiting until
        // the whole body is read would stall any body over the 64 KiB window.
        if data.length() > 0 {
          let (conn_inc, stream_inc) = conn.consume_received(
            data.length(),
            stream_id=req.stream_id,
          )
          if conn_inc > 0 || stream_inc > 0 {
            let update = @buffer.Buffer()
            if conn_inc > 0 {
              update.write_bytesview(@http2.window_update_frame(0, conn_inc))
            }
            if stream_inc > 0 {
              update.write_bytesview(
                @http2.window_update_frame(req.stream_id, stream_inc),
              )
            }
            lock_write(write_lock, transport, update.to_bytes())
          }
        }
        if out.length().to_int64() > limit {
          too_large = true
          done = true
        }
        if end {
          done = true
        }
      }
      Some(@http2.Event::Reset(stream_id=id, ..)) =>
        if id == req.stream_id {
          done = true
        }
      Some(@http2.Event::Goaway(..)) => done = true
      Some(@http2.Event::Ping(payload)) =>
        transport.write_all(@http2.ping_ack_frame(payload)) catch {
          _ => ()
        }
      Some(@http2.Event::SettingsAck) => ()
      Some(@http2.Event::WindowUpdate(..)) => window_cond.broadcast()
      Some(@http2.Event::Headers(next)) =>
        // Another stream opened while this body was in flight. Queue it and
        // keep assembling this body; the loop serves it after this request.
        demux.heads.push(next)
    }
  }
  if too_large {
    None
  } else {
    Some(out.to_bytes())
  }
}

///|
/// A `Payload` over one HTTP/2 request body.
///
/// The handler runs on the reader task (dispatch for a streaming request is
/// inline), so `read` may pull frames itself: DATA for this stream is handed
/// out, DATA for another stream is held or delivered by the same rules the
/// buffered reader uses, and a HEADERS for another stream is queued. The cap
/// comes from the matched route and is enforced on the bytes handed out.
fn h2_payload(
  conn : @http2.Http2Conn,
  transport : &Transport,
  stream_id : Int32,
  demux : Demux,
  window_cond : @async.Cond,
  body : H2Body,
  cap : Int64,
) -> @web.Payload {
  let read = async fn(max_len : Int32) {
    if body.overflow {
      raise @http.BodyError::TooLarge(limit=cap, got=cap + 1L)
    }
    if body.queue.length() > 0 {
      let take = min_i32(body.queue.length(), max_len)
      let chunk = body.queue.to_bytes()[:take].to_owned()
      let rest = body.queue.to_bytes()[take:]
      let fresh = @buffer.Buffer(capacity=rest.length())
      fresh.write_bytesview(rest)
      body.queue = fresh
      return Some(chunk)
    }
    if body.ended {
      return None
    }
    for ;; {
      let event = conn.next() catch { _ => return None }
      match event {
        None => {
          let chunk = transport.read_some(max_len=16384) catch {
            _ => return None
          }
          match chunk {
            None => return None
            Some(data) => conn.feed(data)
          }
        }
        Some(@http2.Event::Data(stream_id=id, data~, end~)) =>
          if id == stream_id {
            if end {
              body.ended = true
            }
            if data.length() > 0 {
              // Replenish the windows as the handler consumes, or a body over
              // the 64 KiB window stalls.
              let (conn_inc, stream_inc) = conn.consume_received(
                data.length(),
                stream_id~,
              )
              if conn_inc > 0 || stream_inc > 0 {
                let update = @buffer.Buffer()
                if conn_inc > 0 {
                  update.write_bytesview(
                    @http2.window_update_frame(0, conn_inc),
                  )
                }
                if stream_inc > 0 {
                  update.write_bytesview(
                    @http2.window_update_frame(stream_id, stream_inc),
                  )
                }
                transport.write_all(update.to_bytes()) catch {
                  _ => ()
                }
              }
            }
            return Some(data)
          } else {
            demux.hold(id, data, end, cap)
          }
        Some(@http2.Event::Reset(stream_id=id, ..)) =>
          if id == stream_id {
            body.ended = true
            return None
          }
        Some(@http2.Event::Goaway(..)) => return None
        Some(@http2.Event::Ping(payload)) =>
          transport.write_all(@http2.ping_ack_frame(payload)) catch {
            _ => ()
          }
        Some(@http2.Event::SettingsAck) => ()
        Some(@http2.Event::WindowUpdate(..)) => window_cond.broadcast()
        Some(@http2.Event::Headers(next)) => demux.heads.push(next)
      }
    }
    None
  }
  @web.Payload::new(read~, limit=Some(cap))
}

///|
/// Write one frame sequence under the connection lock.
///
/// `acquire`/`release` are cancellation-safe, and a truncated frame sequence
/// would desync the peer, so the write holds the lock while it copies the bytes
/// to the transport.
///
/// The release is deferred: `write_all` suspends, and a shutdown cancellation
/// can land inside it, after the acquire and before the release. A plain
/// `release` at the end of the body is skipped on that path, and the leaked
/// lock then blocks every later writer on the connection forever.
async fn lock_write(
  lock : @async.Mutex,
  transport : &Transport,
  frames : Bytes,
) -> Unit {
  lock.acquire()
  defer lock.release()
  transport.write_all(frames) catch {
    _ => ()
  }
}

///|
/// Build the framework header map from an HTTP/2 request. `:authority` is
/// normalized to `Host` once, because the framework and guards read that name.
fn request_headers(req : @http2.StreamRequest) -> @http.Headers {
  let headers = @http.Headers::new()
  for field in req.headers {
    // Peer input, already decoded from HPACK. A field that cannot go on the
    // wire is a malformed request, not a framework invariant: `add` aborts, and
    // an abort here would let one crafted HEADERS frame kill the process. The
    // reader rejects the header block it can (uppercase, connection-specific);
    // anything past that is accepted and the serializer drops it, which is the
    // same treatment http.parse gives a request line field.
    if @http.valid_field_name(field.name) &&
      @http.valid_field_value(field.value) {
      headers.add_unchecked(field.name, field.value)
    }
  }
  match req.authority {
    Some(authority) =>
      if !headers.contains("host") && @http.valid_field_value(authority) {
        headers.add_unchecked("Host", authority)
      }
    None => ()
  }
  headers
}

///|
/// Turn an HTTP/2 request into the framework's request and dispatch it.
async fn dispatch(
  app : @web.App,
  req : @http2.StreamRequest,
  body : Bytes,
) -> @web.Response {
  let headers = request_headers(req)
  let verb = match @http.Method::parse(req.verb) {
    Some(v) => v
    // Defensive: the reader rejects an invalid method before dispatch, but a
    // direct caller must not get a silent GET either.
    None => return @web.Response::text("bad request").status(400)
  }
  let inner = @http.Request::new(
    verb~,
    target=req.target,
    version=@http.Http11,
    headers~,
    body~,
  )
  ignore(body)
  let web_req = @web.Request::new(inner, [])
  app.handle(web_req)
}

///|
/// The status and response fields the HTTP/2 sender should put on the wire.
///
/// RFC 9113 §8.2.2 forbids connection-specific fields; a bodyless status must
/// not advertise a length either (RFC 9110 §8.6). Cookies live on the wrapper
/// and are appended as separate `set-cookie` fields.
fn response_head(response : @web.Response) -> (Int32, Array[@http2.Field]) {
  let status = response.inner().status().code
  let fields = []
  response
  .inner()
  .headers()
  .each(fn(name, value) {
    if is_connection_specific(name) {
      return
    }
    if !response.inner().status().allows_body() &&
      @util.eq_ignore_case(name, "content-length") {
      return
    }
    fields.push(@http2.Field::{ name, value, })
  })
  for cookie in response.cookies() {
    fields.push(@http2.Field::{ name: "set-cookie", value: cookie, })
  }
  // Date is a MUST for non-1xx responses (RFC 9110 §6.6.1); the rule and the
  // value live in `http.date_header`, shared with the HTTP/1.x and HTTP/3
  // serializers. HTTP/2 has its own field list, so it adds the field here.
  let mut has_date = false
  for f in fields {
    if @util.eq_ignore_case(f.name, "date") {
      has_date = true
    }
  }
  if !has_date {
    match @http.date_header(status) {
      Some(value) => fields.push(@http2.Field::{ name: "date", value, })
      None => ()
    }
  }
  (status, fields)
}

///|
/// A `BodySink` that frames each write as HTTP/2 DATA on one stream.
///
/// Writes obey the peer's flow-control window (RFC 9113 §6.9): a writer with no
/// credit waits on the connection condition until a WINDOW_UPDATE arrives, so a
/// slow client cannot make the server overrun the window.
struct H2Sink {
  stream_id : Int32
  conn : @http2.Http2Conn
  transport : &Transport
  lock : @async.Mutex
  cond : @async.Cond
  frame_size : Int32
  mut ended : Bool
}

///|
fn H2Sink::new(
  stream_id : Int32,
  conn : @http2.Http2Conn,
  transport : &Transport,
  lock : @async.Mutex,
  cond : @async.Cond,
  frame_size : Int32,
) -> H2Sink {
  { stream_id, conn, transport, lock, cond, frame_size, ended: false, }
}

///|
async fn H2Sink::finish(self : H2Sink) -> Unit {
  if self.ended {
    return
  }
  self.ended = true
  lock_write(
    self.lock,
    self.transport,
    @http2.encode_data(self.stream_id, b"", end_stream=true),
  )
}

///|
pub impl @web.BodySink for H2Sink with fn write(self, data) {
  if self.ended || data.length() == 0 {
    return
  }
  let mut offset = 0
  while offset < data.length() {
    let credit = self.conn.send_credit(self.stream_id)
    if credit <= 0 {
      if self.conn.is_closed() {
        return
      }
      let _ = @async.with_timeout_opt(1000, async fn() { self.cond.wait() })
      if self.conn.is_closed() {
        return
      }
      continue
    }
    let remaining = data.length() - offset
    let chunk = if credit < remaining { credit } else { remaining }
    let take = if chunk < self.frame_size { chunk } else { self.frame_size }
    lock_write(
      self.lock,
      self.transport,
      @http2.encode_data(
        self.stream_id,
        data[offset:offset + take],
        end_stream=false,
      ),
    )
    self.conn.consume_send(self.stream_id, take)
    offset = offset + take
  }
}

///|
pub impl @web.BodySink for H2Sink with fn end(self) {
  self.finish()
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
