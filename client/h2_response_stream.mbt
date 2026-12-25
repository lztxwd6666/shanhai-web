///|
/// The private session is never published to a pool. Its single caller
/// delivers outside the frame reader and TLS locks, then grants credit.
async fn H2MuxSession::receive_h2_stream(
  self : H2MuxSession,
  url : Url,
  accept : String?,
  authorization : String?,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  let stream = self.start_stream(
    url,
    @http.Get,
    None,
    accept,
    max_body,
    get_fields=match authorization {
      Some(value) => [("authorization", value)]
      None => []
    },
    pull_response=true,
  )
  defer self.leave_stream(stream.id)
  self.write_bytes(stream.head_bytes)
  stream.head_sent = true
  self.consume_h2_stream(stream, url, max_body, on_head, on_chunk)
}

///|
async fn H2MuxSession::consume_h2_stream(
  self : H2MuxSession,
  stream : H2MuxStream,
  url : Url,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  let mut metadata = None
  let mut payload_length = None
  for ;; {
    propagate_response_stream_cancellation()
    if stream.failure is Some(issue) {
      raise H2MuxError::MuxIssue(issue)
    }
    if stream.head is Some(head) && metadata is None {
      let headers = head.fields.map(f => (f.name, f.value))
      let fields = @http.Headers::from_array(headers)
      payload_length = h2_stream_payload_length(head.status, fields)
      if payload_length is Some(n) && n > max_body.to_int64() {
        raise ClientError::BodyTooLarge(max_body.to_int64())
      }
      let value = { status: head.status, headers, url: url.to_string(), }
      on_head(value)
      propagate_response_stream_cancellation()
      metadata = Some(value)
    }
    guard h2_stream_payload_fits(
      payload_length,
      stream.body_len.to_int64(),
      stream.complete,
    ) else {
      raise H2MuxError::MuxIssue(MuxProtocol("response length mismatch"))
    }
    if stream.delivery is Some((data, flow)) {
      stream.delivery = None
      let mut offset = 0
      while offset < data.length() {
        let end = (offset + forward_exchange_chunk_limit).min(data.length())
        propagate_response_stream_cancellation()
        on_chunk(data[offset:end])
        propagate_response_stream_cancellation()
        offset = end
      }
      if flow > 0 && !stream.complete {
        let out = @buffer.Buffer()
        out.write_bytesview(@http2.window_update_frame(0, flow))
        out.write_bytesview(@http2.window_update_frame(stream.id, flow))
        self.write_bytes(out.to_bytes())
      }
    }
    propagate_response_stream_cancellation()
    if stream.complete {
      guard metadata is Some(head) else {
        raise H2MuxError::MuxIssue(MuxProtocol("missing response head"))
      }
      return head
    }
    self.pump_one_frame()
  }
}

///|
/// In H2, an absent length is delimited by END_STREAM, never socket EOF.
/// Bodyless statuses have zero payload even when a 304 describes a nonzero
/// representation length in its metadata.
fn h2_stream_payload_length(
  status : Int32,
  headers : @http.Headers,
) -> Int64? raise H2MuxError {
  let framing = @http.framing_of(headers, is_request=false) catch {
    _ => raise H2MuxError::MuxIssue(MuxProtocol("invalid response framing"))
  }
  guard !headers.contains("transfer-encoding") else {
    raise H2MuxError::MuxIssue(
      MuxProtocol("transfer encoding on HTTP/2 response"),
    )
  }
  if status == 204 || status == 205 || status == 304 {
    return Some(0L)
  }
  match framing {
    @http.Length(n) => Some(n)
    @http.None => Some(0L)
    @http.CloseDelimited => None
    _ => raise H2MuxError::MuxIssue(MuxProtocol("invalid response framing"))
  }
}

///|
/// Check the accepted byte count before any staged DATA reaches the sink.
fn h2_stream_payload_fits(
  length : Int64?,
  accepted : Int64,
  complete : Bool,
) -> Bool {
  match length {
    None => true
    Some(expected) =>
      accepted <= expected && (!complete || accepted == expected)
  }
}

///|
test "H2 response streaming enforces effective payload length before delivery" {
  let omitted = @http.Headers::new()
  let four = @http.Headers::from_array([("Content-Length", "4")])
  let zero = @http.Headers::from_array([("Content-Length", "0")])
  assert_eq(h2_stream_payload_length(200, omitted), None)
  assert_eq(h2_stream_payload_length(200, four), Some(4L))
  assert_eq(h2_stream_payload_length(200, zero), Some(0L))
  assert_eq(h2_stream_payload_length(204, omitted), Some(0L))
  assert_eq(h2_stream_payload_length(205, omitted), Some(0L))
  assert_eq(h2_stream_payload_length(304, four), Some(0L))
  assert_true(h2_stream_payload_fits(Some(4L), 3L, false))
  assert_true(h2_stream_payload_fits(Some(4L), 4L, true))
  assert_true(h2_stream_payload_fits(None, 4L, true))
  assert_false(h2_stream_payload_fits(Some(4L), 5L, false))
  assert_false(h2_stream_payload_fits(Some(4L), 3L, true))
  assert_false(h2_stream_payload_fits(Some(0L), 1L, false))
}
