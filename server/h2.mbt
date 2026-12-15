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
  let write_lock = @async.Mutex::Mutex()
  // Bodies and heads for streams the reader is not assembling; the reader
  // would otherwise append another stream's DATA to the current body.
  let demux = Demux::new()
  // Response writers wait on this when the peer's flow-control window is
  // exhausted; the reader broadcasts when a WINDOW_UPDATE arrives.
  let window_cond = @async.Cond::Cond()
  // The highest stream this driver actually dispatched to a handler. GOAWAY
  // advertises this, not `conn.last_stream_id()`: the state machine advances
  // the latter when HEADERS arrives, so a stream whose body never finished and
  // that was never dispatched would be advertised as processed and could not
  // be retried (RFC 9113 §6.8).
  let highest_dispatched = @ref.Ref(0)
  // Tasks are tracked so the loop waits for them on shutdown and a connection
  // error does not leave handlers running against a dead socket.
  @async.with_task_group(group => {
    // A response writer that is waiting for a flow-control window must wake
    // when the connection ends. This runs after every stream child has
    // terminated, so a writer still inside the group always sees the
    // broadcast; a plain `defer` here would run before the children finish.
    group.add_defer(() => {
      conn.mark_closed()
      window_cond.broadcast()
    })
    // Cancellation is a shutdown request: stop reading, then (below) send
    // GOAWAY and let the group drain the streams that were already
    // dispatched. Only the read loop is wrapped, not the task group.
    let outcome = @async.handle_cancellation(async fn() {
      for ;; {
        // Serve queued heads first: they arrived while another stream's body
        // was being read and must run in frame order.
        if demux.heads.length() > 0 {
          let next = demux.heads.remove(0)
          serve_h2_request(
            app, conn, transport, group, demux, highest_dispatched, window_cond,
            write_lock, next,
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
              // deadline a peer that opened the connection and said nothing
              // held a slot for the process's lifetime, and a shutdown that
              // waits for in-flight work waited for it too. The same
              // `idle_timeout_ms` HTTP/1.x uses closes it.
              let chunk = @async.with_timeout_opt(idle_timeout_ms, async fn() {
                transport.read_some(max_len=16384)
              }) catch {
                _ => return
              }
              let chunk = match chunk {
                Some(c) => c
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
              app, conn, transport, group, demux, highest_dispatched, window_cond,
              write_lock, req,
            )
          Some(@http2.Event::Ping(payload)) =>
            lock_write(write_lock, transport, @http2.ping_ack_frame(payload))
          Some(@http2.Event::SettingsAck) => ()
          Some(@http2.Event::WindowUpdate(..)) => window_cond.broadcast()
          Some(@http2.Event::Data(..)) => ()
          Some(@http2.Event::Reset(..)) => ()
          Some(@http2.Event::Goaway(..)) => return
        }
      }
    })
    match outcome {
      None => {
        // Shutdown: wake writers blocked on the flow-control window, then
        // tell the peer which streams may have been processed (NO_ERROR
        // distinguishes this from a protocol failure). The write is
        // protected: it must go out even though this task is cancelled.
        window_cond.broadcast()
        @async.protect_from_cancel(async fn() {
          lock_write(
            write_lock,
            transport,
            @http2.goaway_frame(highest_dispatched.val, @http2.error_no_error()),
          )
        })
      }
      Some(_) => ()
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
          // Another stream's body. Hold it (bounded) until its head is served;
          // appending it here would merge two requests into one body.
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
        // Another stream opened while this body was in flight. Queue its head
        // and keep assembling this body; the loop serves it afterwards.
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
  // A cancellation signal is not catchable, so without a `defer` a cancelled
  // write would skip `release` and leak the lock for the connection's
  // lifetime. `acquire`/`release` are cancellation-safe, and the defer runs
  // on the cancellation path too.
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
    // an abort here would let one crafted HEADERS frame kill the process.
    if @http.valid_field_name(field.name) &&
      @http.valid_field_value(field.value) {
      headers.add_unchecked(field.name, field.value)
    }
  }
  apply_authority(headers, req.authority)
  headers
}

///|
/// Turn an HTTP/2 request into the framework's request and dispatch it.
///
/// `verb` is the method the reader already parsed. Passing it in keeps one
/// parse per request and lets the streaming branch apply the same
/// HEAD/bodyless rule as the other drivers.
async fn dispatch(
  app : @web.App,
  req : @http2.StreamRequest,
  body : Bytes,
  verb : @http.Method,
  payload? : @web.Payload,
) -> @web.Response {
  let headers = request_headers(req)
  let inner = @http.Request::new(
    verb~,
    target=req.target,
    version=@http.Http11,
    headers~,
    body~,
  )
  ignore(body)
  let web_req = @web.Request::new(inner, [])
  // A route registered with `streaming=true` reads through `body_stream()`.
  // The driver has already assembled the body under the route cap. The
  // payload still honors the handler's requested read size; it does not
  // represent a transport-backed streaming read on HTTP/2.
  let web_req = match payload {
    Some(p) => web_req.with_payload(p)
    None => web_req
  }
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
  // A sized stream declares its length in the response, not in a header. The
  // driver synthesizes the field here, so the head and the body cannot
  // disagree. An existing field wins, so there is never more than one.
  match response.stream_length() {
    Some(n) =>
      if response.inner().status().allows_body() &&
        !h2_has_content_length(fields) {
        fields.push(@http2.Field::{
          name: "content-length",
          value: n.to_string(),
        })
      }
    None => ()
  }
  // Date is a MUST for non-1xx responses (RFC 9110 §6.6.1). `date_header`
  // owns the status rule and is shared with the HTTP/1.x serializer and the
  // HTTP/3 driver, so the three protocols cannot disagree.
  match @http.date_header(status) {
    Some(date) => {
      let mut has_date = false
      for f in fields {
        if @util.eq_ignore_case(f.name, "date") {
          has_date = true
        }
      }
      if !has_date {
        fields.push(@http2.Field::{ name: "date", value: date, })
      }
    }
    None => ()
  }
  (status, fields)
}

///|
/// Whether the field list already carries a `Content-Length`.
fn h2_has_content_length(fields : Array[@http2.Field]) -> Bool {
  for f in fields {
    if @util.eq_ignore_case(f.name, "content-length") {
      return true
    }
  }
  false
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
  /// The length the head declared, when the response declared one.
  declared : Int64?
  /// How many body bytes have been written.
  mut written : Int64
  /// Whether the producer wrote past the declared length.
  mut failed : Bool
}

///|
fn H2Sink::new(
  stream_id : Int32,
  conn : @http2.Http2Conn,
  transport : &Transport,
  lock : @async.Mutex,
  cond : @async.Cond,
  frame_size : Int32,
  declared~ : Int64? = None,
) -> H2Sink {
  {
    stream_id,
    conn,
    transport,
    lock,
    cond,
    frame_size,
    ended: false,
    declared,
    written: 0,
    failed: false,
  }
}

///|
async fn H2Sink::finish(self : H2Sink) -> Unit {
  if self.ended {
    return
  }
  self.ended = true
  // The head promised a length and the body does not have it. The stream is
  // broken, so it is reset: the peer learns the response is incomplete, and
  // the connection stays usable for the other streams it carries (RFC 9113
  // §5.1).
  match self.declared {
    Some(n) =>
      if self.written != n || self.failed {
        lock_write(
          self.lock,
          self.transport,
          @http2.rst_stream_frame(self.stream_id, @http2.error_internal()),
        )
        self.conn.finish_stream(self.stream_id)
        return
      }
    None => ()
  }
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
  // A sized stream must not write past its declared length: the peer counts
  // the bytes and would read the next frame as part of this body.
  let mut limit = data.length()
  match self.declared {
    Some(n) => {
      let remaining = n - self.written
      if remaining <= 0L {
        self.failed = true
        return
      }
      if remaining < limit.to_int64() {
        limit = remaining.to_int()
        self.failed = true
      }
    }
    None => ()
  }
  let mut offset = 0
  while offset < limit {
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
    let remaining = limit - offset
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
  self.written = self.written + limit.to_int64()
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

///|
/// Assemble one HTTP/2 request and dispatch it.
///
/// Reads this stream's body, holding frames that belong to other streams in
/// `demux`, then runs the handler on its own task so a slow handler does not
/// delay another stream's response.
async fn serve_h2_request(
  app : @web.App,
  conn : @http2.Http2Conn,
  transport : &Transport,
  group : @async.TaskGroup,
  demux : Demux,
  highest_dispatched : @ref.Ref[Int32],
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
  let matched = app.lookup(probe)
  let cap = match matched.body_limit() {
    Some(n) => n
    None => default_body_limit
  }
  let streaming = matched.is_streaming()
  match
    read_request_body(conn, transport, req, demux, window_cond, write_lock, cap) {
    None => {
      // Over the route's cap. Answer 413 like HTTP/1.x and HTTP/3 instead of
      // only resetting the stream, which tells the client nothing. The reset
      // with NO_ERROR stops the rest of the body (RFC 9113 §8.1 permits a
      // response before the request is complete).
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
      //
      // Record the stream as dispatched before the task starts: this is
      // exactly the set GOAWAY may advertise as processed.
      highest_dispatched.val = req.stream_id
      group.spawn_bg(no_wait=false, () => {
        // The handler is accepted work: a shutdown cancellation must
        // not interrupt it, or an already-dispatched response would be
        // lost. The shield ends when the response is in hand.
        let payload : @web.Payload? = if streaming {
          let remaining = body.length().to_int64()
          let offset = Ref(0)
          Some(
            @web.Payload::new(
              read=fn(max_len) {
                let start = offset.val
                let left = body.length() - start
                if left == 0 {
                  None
                } else {
                  let count = if max_len < 0 { 0 } else { max_len }
                  let end = start + (if count < left { count } else { left })
                  offset.val = end
                  Some(body[start:end].to_owned())
                }
              },
              remaining=Some(remaining),
              limit=Some(cap),
            ),
          )
        } else {
          None
        }
        let response = @async.protect_from_cancel(async fn() {
          dispatch(app, req, body, verb, payload?)
        })
        // HTTP/2 has no Upgrade dance; a 101 would be invalid.
        match response.take_upgrade() {
          Some(_) => {
            @async.protect_from_cancel(async fn() {
              lock_write(
                write_lock,
                transport,
                @http2.encode_response(
                  req.stream_id,
                  501,
                  [],
                  @utf8.encode("upgrade is not supported over HTTP/2"),
                  max_frame_size=frame_size,
                ),
              )
              conn.finish_stream(req.stream_id)
            })
            return
          }
          None => ()
        }
        let (status, fields) = response_head(response)
        if response.is_streaming() {
          // A HEAD (or a bodyless status) describes the body a GET
          // would return; it must not run the producer, and the
          // stream ends with the head.
          if !should_run_producer(verb, response.inner().status()) {
            @async.protect_from_cancel(async fn() {
              lock_write(
                write_lock,
                transport,
                @http2.encode_headers(
                  req.stream_id,
                  status,
                  fields,
                  end_stream=true,
                ),
              )
            })
            conn.finish_stream(req.stream_id)
            return
          }
          // SSE and chunked downloads: head, then one DATA frame per
          // write (flow-controlled by H2Sink), then END_STREAM. The
          // head is produced output, so it is protected; the producer
          // itself runs unshielded so it can observe shutdown.
          @async.protect_from_cancel(async fn() {
            lock_write(
              write_lock,
              transport,
              @http2.encode_headers(
                req.stream_id,
                status,
                fields,
                end_stream=false,
              ),
            )
          })
          let sink = H2Sink::new(
            req.stream_id,
            conn,
            transport,
            write_lock,
            window_cond,
            frame_size,
            declared=response.stream_length(),
          )
          let mut producer_failed = false
          let produced = match response.take_stream() {
            Some(produce) =>
              @async.handle_cancellation(async fn() {
                produce(sink) catch {
                  _ => producer_failed = true
                }
              })
            None => Some(())
          }
          // A producer that failed leaves the body truncated. END_STREAM
          // would claim it complete, so reset the stream instead.
          if producer_failed {
            lock_write(
              write_lock,
              transport,
              @http2.rst_stream_frame(req.stream_id, @http2.error_internal()),
            )
            conn.finish_stream(req.stream_id)
            return
          }
          // END_STREAM only for a producer that ran to completion. A
          // cancelled one is truncated, and the connection close is
          // what tells the peer (writing END_STREAM would claim a
          // complete response).
          match produced {
            Some(_) => @async.protect_from_cancel(async fn() { sink.finish() })
            None => ()
          }
          conn.finish_stream(req.stream_id)
        } else {
          let body_bytes = response.inner().wire_body(verb)
          // Headers first, without END_STREAM when a body follows.
          // The head is produced output, so it is protected.
          @async.protect_from_cancel(async fn() {
            lock_write(
              write_lock,
              transport,
              @http2.encode_headers(
                req.stream_id,
                status,
                fields,
                end_stream=body_bytes.length() == 0,
              ),
            )
          })
          if body_bytes.length() > 0 {
            // Respect the peer's flow-control window (RFC 9113 §6.9):
            // send at most the credit it has granted, and wait for
            // WINDOW_UPDATE when it is zero. The wait is deliberately
            // outside the shield: a writer blocked on a window that
            // will never grow must observe shutdown, or the group
            // could never drain it.
            let mut offset = 0
            while offset < body_bytes.length() {
              let credit = conn.send_credit(req.stream_id)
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
              // Each DATA frame is produced output: protect the write,
              // not the window wait above it.
              @async.protect_from_cancel(async fn() {
                lock_write(
                  write_lock,
                  transport,
                  @http2.encode_data(
                    req.stream_id,
                    body_bytes[offset:offset + take],
                    end_stream=last,
                  ),
                )
              })
              conn.consume_send(req.stream_id, take)
              offset = offset + take
            }
          }
          // Both sides are done: drop the stream so it stops counting
          // against the concurrency limit.
          conn.finish_stream(req.stream_id)
        }
      })
    }
  }
}
