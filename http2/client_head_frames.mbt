///|
/// The decoded informational or final response head from one frame sequence.
pub struct ClientHeadFrames {
  stream_id : Int32
  head : ClientResponseHead
  end_stream : Bool
}

///|
/// Decode one already-collected HEADERS/CONTINUATION sequence (RFC 9113 §6.2
/// and §6.10). Reuse the same Decoder across a connection's field sections.
/// This does not buffer arriving frames, interpret trailers, or update any
/// stream state. The driver owns those operations and frame collection bounds.
pub fn Decoder::decode_client_head_frames(
  self : Decoder,
  frames : Array[Frame],
) -> ClientHeadFrames raise Http2Error {
  let (stream_id, fields, end_stream) = self.decode_client_field_frames(frames)
  guard parse_client_response_head(fields) is Some(head) else {
    raise Stream(stream_id, error_protocol(), "invalid response head")
  }
  guard !end_stream || head.status >= 200 else {
    raise Stream(
      stream_id,
      error_protocol(),
      "informational response ended stream",
    )
  }
  { stream_id, head, end_stream, }
}

///|
fn Decoder::decode_client_field_frames(
  self : Decoder,
  frames : Array[Frame],
) -> (Int32, Array[Field], Bool) raise Http2Error {
  guard frames.get(0) is Some(first) && first.header.kind is Headers else {
    raise Connection(error_protocol(), "expected response HEADERS")
  }
  let stream_id = first.header.stream_id
  guard stream_id > 0 && (stream_id & 1) == 1 else {
    raise Connection(error_protocol(), "expected a client-initiated stream")
  }
  let initial = payload_fragment(first) catch {
    _ => raise Connection(error_protocol(), "bad response HEADERS payload")
  }
  let block = @buffer.Buffer()
  for i in 0..<frames.length() {
    let frame = frames[i]
    guard (i == 0 || frame.header.kind is Continuation) &&
      frame.header.stream_id == stream_id &&
      ((frame.header.flags & flag_end_headers()) != 0) ==
      (i == frames.length() - 1) else {
      raise Connection(
        error_protocol(),
        "incomplete or interleaved response field section",
      )
    }
    let fragment = if i == 0 { initial } else { frame.payload }
    guard fragment.length() <= max_header_block - block.length() else {
      raise Connection(error_compression(), "response field section too large")
    }
    block.write_bytesview(fragment)
  }
  let fields = self.decode(block.to_bytes()) catch {
    _ =>
      raise Connection(
        error_compression(),
        "invalid response field compression",
      )
  }
  (stream_id, fields, (first.header.flags & flag_end_stream()) != 0)
}
