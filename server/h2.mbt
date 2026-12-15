///|
/// The HTTP/2 connection driver: the bridge from the `http2` state machine to
/// the same `App` that serves HTTP/1.x.
///
/// One reader owns protocol state and routes DATA to the corresponding
/// request. Independent handler tasks serialize frame sequences using the
/// connection's write lock.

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
  // Response writers wait on this when the peer's flow-control window is
  // exhausted; the reader broadcasts when a WINDOW_UPDATE arrives.
  let window_cond = @async.Cond::Cond()
  @async.with_task_group(group => {
    let reader : H2Reader = {
      app,
      group,
      conn,
      transport,
      lock: write_lock,
      windows: window_cond,
      pending: Map([]),
      highest_dispatched: 0,
    }
    // Cancellation is a shutdown request: stop reading, then (below) send
    // GOAWAY and let the group drain the streams that were already
    // dispatched. Only the read loop is wrapped, not the task group.
    let outcome = @async.handle_cancellation(async fn() {
      for ;; {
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
              @http2.goaway_frame(reader.highest_dispatched, code),
            )
            return
          }
          @http2.Http2Error::Stream(stream_id, code, _msg) => {
            reader.cancel_upload(stream_id)
            lock_write(
              write_lock,
              transport,
              @http2.rst_stream_frame(stream_id, code),
            )
            continue
          }
        }
        ack_h2_settings(conn, transport, write_lock, window_cond)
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
          Some(@http2.Event::Headers(req)) => reader.head(req)
          Some(@http2.Event::Ping(payload)) =>
            lock_write(write_lock, transport, @http2.ping_ack_frame(payload))
          Some(@http2.Event::SettingsAck) => ()
          Some(@http2.Event::WindowUpdate(..)) => window_cond.broadcast()
          Some(@http2.Event::Data(stream_id~, data~, end~)) =>
            reader.data(stream_id, data, end)
          Some(@http2.Event::Reset(stream_id~, ..)) =>
            reader.cancel_upload(stream_id)
          Some(@http2.Event::Goaway(..)) => return
        }
      }
    })
    reader.stop_reading()
    match outcome {
      None =>
        // Shutdown: wake writers blocked on the flow-control window, then
        // tell the peer which streams may have been processed (NO_ERROR
        // distinguishes this from a protocol failure). The write is
        // protected: it must go out even though this task is cancelled.
        @async.protect_from_cancel(async fn() {
          lock_write(
            write_lock,
            transport,
            @http2.goaway_frame(
              reader.highest_dispatched,
              @http2.error_no_error(),
            ),
          )
        })
      Some(_) => ()
    }
  })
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
      if self.conn.is_closed() || !self.conn.has_stream(self.stream_id) {
        return
      }
      let _ = @async.with_timeout_opt(1000, async fn() { self.cond.wait() })
      if self.conn.is_closed() || !self.conn.has_stream(self.stream_id) {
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
/// Send an already-dispatched response on its own stream.
async fn H2Reader::respond(
  self : H2Reader,
  id : Int32,
  verb : @http.Method,
  response : @web.Response,
) -> Unit {
  let conn = self.conn
  let transport = self.transport
  let write_lock = self.lock
  let window_cond = self.windows
  let frame_size = conn.max_frame_size()
  // HTTP/2 has no Upgrade dance; a 101 would be invalid.
  match response.take_upgrade() {
    Some(_) => {
      @async.protect_from_cancel(async fn() {
        lock_write(
          write_lock,
          transport,
          @http2.encode_response(
            id,
            501,
            [],
            @utf8.encode("upgrade is not supported over HTTP/2"),
            max_frame_size=frame_size,
          ),
        )
        conn.finish_stream(id)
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
          @http2.encode_headers(id, status, fields, end_stream=true),
        )
      })
      conn.finish_stream(id)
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
        @http2.encode_headers(id, status, fields, end_stream=false),
      )
    })
    let sink = H2Sink::new(
      id,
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
        @http2.rst_stream_frame(id, @http2.error_internal()),
      )
      conn.finish_stream(id)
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
    conn.finish_stream(id)
  } else {
    let body_bytes = response.inner().wire_body(verb)
    // Headers first, without END_STREAM when a body follows.
    // The head is produced output, so it is protected.
    @async.protect_from_cancel(async fn() {
      lock_write(
        write_lock,
        transport,
        @http2.encode_headers(
          id,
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
        let credit = conn.send_credit(id)
        if credit <= 0 {
          if conn.is_closed() || !conn.has_stream(id) {
            return
          }
          let _ = @async.with_timeout_opt(1000, async fn() {
            window_cond.wait()
          })
          if conn.is_closed() || !conn.has_stream(id) {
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
              id,
              body_bytes[offset:offset + take],
              end_stream=last,
            ),
          )
        })
        conn.consume_send(id, take)
        offset = offset + take
      }
    }
    // Both sides are done: drop the stream so it stops counting
    // against the concurrency limit.
    conn.finish_stream(id)
  }
}
