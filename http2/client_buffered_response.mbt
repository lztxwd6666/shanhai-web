///|
/// A complete buffered response and the count of frames it consumed.
pub struct ClientBufferedResponse {
  head : ClientResponseHead
  body : Bytes
  consumed_frames : Int32
}

///|
/// Decode a prefix containing one complete, non-interleaved GET/HEAD response.
/// Frames must already be parsed and contain only this stream until its end;
/// the caller handles connection control, flow credit, and content lengths.
/// Informational heads are decoded but not retained. Trailers are unsupported.
/// Do not replay a prefix on the same decoder after failure.
pub fn Decoder::decode_client_buffered_response(
  self : Decoder,
  frames : Array[Frame],
  stream_id~ : Int32,
  verb~ : @http.Method,
  max_frames~ : Int32,
  max_body_bytes~ : Int32,
) -> ClientBufferedResponse raise Http2Error {
  guard max_frames > 0 && max_body_bytes >= 0 else {
    raise Stream(stream_id, error_cancel(), "invalid response budgets")
  }
  let mut sequence = ClientResponseSequence::new(stream_id, verb)
  let body = @buffer.Buffer()
  let section = []
  let mut final_head = None
  for i in 0..<frames.length() {
    guard i < max_frames else {
      raise Stream(stream_id, error_cancel(), "response frame budget exhausted")
    }
    let frame = frames[i]
    guard frame.header.stream_id == stream_id else {
      raise Stream(stream_id, error_protocol(), "expected response stream")
    }
    if section.length() > 0 || frame.header.kind is Headers {
      guard section.is_empty() || frame.header.kind is Continuation else {
        raise Connection(error_protocol(), "expected response CONTINUATION")
      }
      section.push(frame)
      if (frame.header.flags & flag_end_headers()) != 0 {
        let decoded = self.decode_client_head_frames(section)
        sequence = sequence.receive_head(
          decoded.head,
          end_stream=decoded.end_stream,
        )
        if decoded.head.status >= 200 {
          final_head = Some(decoded.head)
        }
        section.clear()
      }
    } else {
      let data = decode_client_response_data(frame) catch {
        _ => raise Stream(stream_id, error_protocol(), "expected response DATA")
      }
      sequence = sequence.receive_data(data)
      guard max_body_bytes >= body.length() &&
        data.body.length() <= max_body_bytes - body.length() else {
        raise Stream(
          stream_id,
          error_cancel(),
          "response body budget exhausted",
        )
      }
      body.write_bytesview(data.body)
    }
    if sequence.is_complete() && final_head is Some(head) {
      return { head, body: body.to_bytes(), consumed_frames: i + 1, }
    }
  }
  raise Stream(stream_id, error_protocol(), "incomplete buffered response")
}
