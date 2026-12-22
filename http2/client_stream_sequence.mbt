///|
/// Receive-side sequence for one GET, HEAD, OPTIONS, DELETE, POST, PUT, or PATCH response without trailers.
/// This state retains neither frame payloads nor response fields.
pub struct ClientResponseSequence {
  priv stream_id : Int32
  priv head_request : Bool
  priv phase : ClientResponsePhase
}

///|
priv enum ClientResponsePhase {
  AwaitingFinalHead
  ReceivingData(Bool)
  Complete
}

///|
/// Start tracking a response on a caller-assigned client stream.
pub fn ClientResponseSequence::new(
  stream_id : Int32,
  verb : @http.Method,
) -> ClientResponseSequence raise Http2Error {
  guard stream_id > 0 &&
    (stream_id & 1) == 1 &&
    verb
    is (@http.Get
    | @http.Head
    | @http.Options
    | @http.Delete
    | @http.Post
    | @http.Put
    | @http.Patch) else {
    raise Connection(error_protocol(), "unsupported method on a client stream")
  }
  { stream_id, head_request: verb is @http.Head, phase: AwaitingFinalHead, }
}

///|
/// Advance with a decoded field section from this stream. Informational
/// heads do not open the DATA phase. Trailers are not handled here.
pub fn ClientResponseSequence::receive_head(
  self : ClientResponseSequence,
  head : ClientResponseHead,
  end_stream~ : Bool,
) -> ClientResponseSequence raise Http2Error {
  guard self.phase is AwaitingFinalHead else {
    raise Stream(self.stream_id, error_protocol(), "unexpected response head")
  }
  if head.status < 200 {
    guard !end_stream else {
      raise Stream(
        self.stream_id,
        error_protocol(),
        "informational response ended stream",
      )
    }
    return self
  }
  let body_allowed = !self.head_request &&
    head.status != 204 &&
    head.status != 205 &&
    head.status != 304
  let phase = if end_stream { Complete } else { ReceivingData(body_allowed) }
  { ..self, phase, }
}

///|
/// Advance with a decoded DATA fragment. The caller owns receive-window
/// accounting, content-length checks, and body delivery.
pub fn ClientResponseSequence::receive_data(
  self : ClientResponseSequence,
  data : ClientResponseData,
) -> ClientResponseSequence raise Http2Error {
  guard data.stream_id == self.stream_id &&
    self.phase is ReceivingData(body_allowed) &&
    (body_allowed || data.body.is_empty()) else {
    raise Stream(self.stream_id, error_protocol(), "unexpected response DATA")
  }
  if data.end_stream {
    { ..self, phase: Complete, }
  } else {
    self
  }
}

///|
/// Whether the final head or a DATA fragment ended this response.
pub fn ClientResponseSequence::is_complete(
  self : ClientResponseSequence,
) -> Bool {
  self.phase is Complete
}
