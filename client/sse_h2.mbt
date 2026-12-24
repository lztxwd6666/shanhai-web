///|
/// A private one-stream reader; no background task may pump a second DATA
/// frame while the SSE decoder owns slices from the first one.
async fn H2MuxSession::consume_sse_h2(
  self : H2MuxSession,
  endpoint : Url,
  max_body : Int32,
  max_bytes : Int32,
  last_event_id : String?,
  authorization : String?,
  on_event : async (@sse.ReceivedEvent) -> Bool,
  server_stopped? : Ref[Bool],
  on_retry_ms? : (Int32) -> Unit,
) -> (@sse.ClientEventEnd, String?) {
  // The same cursor and authorization were validated before dialing.
  let fields = []
  if authorization is Some(value) {
    fields.push(("authorization", value))
  }
  if last_event_id is Some(value) && !value.is_empty() {
    guard value.length() <= @http.default_limits.line &&
      @utf8.encode(value).length() <= @http.default_limits.line else {
      raise ClientError::Io("HTTP/2 SSE cursor exceeds the header limit")
    }
    fields.push(("last-event-id", value))
  }
  let stream = self.start_stream(
    endpoint,
    @http.Get,
    None,
    Some("text/event-stream"),
    max_body,
    get_fields=fields,
    pull_response=true,
  )
  defer self.leave_stream(stream.id)
  self.write_bytes(stream.head_bytes)
  stream.head_sent = true
  let head = self.sse_h2_head(stream)
  let headers = @http.Headers::from_array(
    head.fields.map(f => (f.name, f.value)),
  )
  let payload_length = h2_stream_payload_length(head.status, headers)
  if head.status == 204 && server_stopped is Some(flag) {
    guard !headers.contains("content-length") else {
      raise ClientError::Io("expected bodyless HTTP/2 204 for SSE")
    }
    // A 204 is a terminal application result only after HTTP completion.
    let read = self.sse_h2_reader(stream, payload_length)
    guard read(1) is None else {
      raise ClientError::Io("expected bodyless HTTP/2 204 for SSE")
    }
    flag.val = true
    return (@sse.EndOfInput, None)
  }
  guard head.status == 200 else {
    raise ClientError::Io("expected HTTP/2 200 for SSE")
  }
  check_sse_media(headers)
  if payload_length is Some(n) && n > max_body.to_int64() {
    raise ClientError::BodyTooLarge(max_body.to_int64())
  }
  @sse.consume_client_events_with_cursor(
    read=self.sse_h2_reader(stream, payload_length),
    on_event~,
    max_bytes~,
    initial_id=last_event_id.unwrap_or(""),
    on_retry_ms?,
  )
}

///|
async fn H2MuxSession::sse_h2_head(
  self : H2MuxSession,
  stream : H2MuxStream,
) -> @http2.ClientResponseHead {
  for ;; {
    if stream.failure is Some(issue) {
      raise H2MuxError::MuxIssue(issue)
    }
    if stream.head is Some(head) {
      return head
    }
    self.pump_one_frame()
  }
}

///|
/// Only the next decoder pull acknowledges the previous frame. An early
/// callback stop or exact byte budget therefore does not fetch or grant
/// credit for another frame. END_STREAM, not socket EOF, commits a cursor.
fn H2MuxSession::sse_h2_reader(
  self : H2MuxSession,
  stream : H2MuxStream,
  payload_length : Int64?,
) -> async (Int32) -> Bytes? {
  let mut pending = b""[:]
  let mut credit = 0
  async fn(limit) {
    for ;; {
      @async.pause()
      if stream.failure is Some(issue) {
        raise H2MuxError::MuxIssue(issue)
      }
      guard h2_stream_payload_fits(
        payload_length,
        stream.body_len.to_int64(),
        stream.complete,
      ) else {
        raise H2MuxError::MuxIssue(MuxProtocol("response length mismatch"))
      }
      if !pending.is_empty() {
        let take = pending.length().min(limit)
        let part = pending[:take].to_owned()
        pending = pending[take:]
        return Some(part)
      }
      if credit > 0 && !stream.complete {
        let out = @buffer.Buffer()
        out.write_bytesview(@http2.window_update_frame(0, credit))
        out.write_bytesview(@http2.window_update_frame(stream.id, credit))
        self.write_bytes(out.to_bytes())
      }
      credit = 0
      if stream.delivery is Some((bytes, flow)) {
        stream.delivery = None
        pending = bytes
        credit = flow
        continue
      }
      if stream.complete {
        return None
      }
      self.pump_one_frame()
    }
  }
}
