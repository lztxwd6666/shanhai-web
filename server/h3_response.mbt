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
      | "te"
      | "content-length"
      | "upgrade" => ()
      _ => headers.push((lower, value))
    }
  })
  for cookie in response.cookies() {
    headers.push(("set-cookie", cookie))
  }
  // HEAD describes the GET representation. Never forward a stale field
  // when the producer or the buffered bytes determine the actual length.
  let length = if response.is_streaming() {
    response.stream_length()
  } else {
    response.content_length()
  }
  if response.inner().status().allows_body() && length is Some(n) && n >= 0L {
    headers.push(("content-length", n.to_string()))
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
/// Stream-local writes preserve the unsent suffix while the shared UDP loop
/// receives credit and ACKs (RFC 9000 §4, quiche h3::Connection::send_body).
async fn H3Connection::write_chunk(
  self : H3Connection,
  stream_id : Int64,
  data : Bytes,
) -> Unit {
  let mut offset = 0
  while offset < data.length() {
    // Bound copies into the FFI even when the peer grants only a small window.
    let stop = offset + (data.length() - offset).min(16384)
    let accepted = self.conn.try_send_body(
      stream_id,
      data[offset:stop],
      fin=false,
    )
    self.flush()
    match accepted {
      Some(n) if n > 0 => offset = offset + n
      _ => self.progress.wait()
    }
  }
}

///|
/// Do not FIN until the producer has returned successfully, even if it
/// explicitly ended its sink. Failed producers reset just this stream.
async fn write_h3_response(
  app : @web.App,
  state : H3Connection,
  stream_id : Int64,
  pending : PendingRequest,
) -> Unit {
  let (verb, response) = pending.dispatch(app)
  let (headers, _) = h3_response_head(response)
  let payload = response.inner().wire_body(verb)
  let has_body = if response.is_streaming() {
    should_run_producer(verb, response.inner().status())
  } else {
    payload.length() > 0
  }
  while !state.conn.try_send_response(stream_id, headers, fin=!has_body) {
    state.flush()
    state.progress.wait()
  }
  state.flush()
  if !has_body {
    return
  }
  match response.take_stream() {
    Some(produce) => {
      let sink : H3Sink = {
        state,
        stream_id,
        expected: response.stream_length(),
        written: 0L,
        failed: false,
        ended: false,
      }
      produce(sink)
      if sink.failed || (sink.expected is Some(n) && n != sink.written) {
        raise Failure("incomplete HTTP/3 stream")
      }
    }
    None => state.write_chunk(stream_id, payload)
  }
  while state.conn.try_send_body(stream_id, b"", fin=true) is None {
    state.flush()
    state.progress.wait()
  }
  state.flush()
}

///|
struct H3Sink {
  state : H3Connection
  stream_id : Int64
  expected : Int64?
  mut written : Int64
  mut failed : Bool
  mut ended : Bool
}

///|
pub impl @web.BodySink for H3Sink with fn write(self, data) {
  if self.ended || data.length() == 0 {
    return
  }
  if self.expected is Some(n) && data.length().to_int64() > n - self.written {
    self.failed = true
    raise Failure("HTTP/3 stream exceeded its declared length")
  }
  errdefer {
    self.failed = true
  }
  self.state.write_chunk(self.stream_id, data)
  self.written = self.written + data.length().to_int64()
}

///|
pub impl @web.BodySink for H3Sink with fn end(self) {
  self.ended = true
}
