///|
/// A complete buffered response and the count of frames it consumed.
pub struct ClientBufferedResponse {
  head : ClientResponseHead
  body : Bytes
  consumed_frames : Int32
}

///|
/// Decode a prefix containing one complete, non-interleaved GET, HEAD, OPTIONS or POST response.
/// Frames must already be parsed and contain only this stream until its end;
/// the caller handles connection control and flow credit. For responses that
/// can carry content, any Content-Length must match the decoded body.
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
  self.decode_client_response_frames(
    frames,
    stream_id~,
    verb~,
    max_frames~,
    max_body_bytes~,
    accept_trailers=false,
  ).response
}

///|
/// One buffered response with optional final metadata kept separate from its
/// initial response fields. No trailer fields are merged into the head.
pub struct ClientBufferedResponseWithTrailers {
  response : ClientBufferedResponse
  trailers : Array[Field]
}

///|
/// Decode a complete buffered response prefix, admitting a terminal trailer
/// section. All existing frame, body, single-stream and length rules apply.
/// This works with already-collected frames only, not the one-shot driver.
pub fn Decoder::decode_client_buffered_response_with_trailers(
  self : Decoder,
  frames : Array[Frame],
  stream_id~ : Int32,
  verb~ : @http.Method,
  max_frames~ : Int32,
  max_body_bytes~ : Int32,
) -> ClientBufferedResponseWithTrailers raise Http2Error {
  self.decode_client_response_frames(
    frames,
    stream_id~,
    verb~,
    max_frames~,
    max_body_bytes~,
    accept_trailers=true,
  )
}

///|
fn Decoder::decode_client_response_frames(
  self : Decoder,
  frames : Array[Frame],
  stream_id~ : Int32,
  verb~ : @http.Method,
  max_frames~ : Int32,
  max_body_bytes~ : Int32,
  accept_trailers~ : Bool,
) -> ClientBufferedResponseWithTrailers raise Http2Error {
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
        if accept_trailers && final_head is Some(head) {
          let (_, trailers, end_stream) = self.decode_client_field_frames(
            section,
          )
          guard end_stream &&
            valid_trailers(trailers) &&
            !trailers.any(field => {
              field.name == "content-length" ||
              field.name == "te" ||
              field.name == "trailer"
            }) else {
            raise Stream(
              stream_id,
              error_protocol(),
              "invalid response trailers",
            )
          }
          check_client_response_length(stream_id, verb, head, body.length())
          return {
            response: { head, body: body.to_bytes(), consumed_frames: i + 1, },
            trailers,
          }
        }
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
      check_client_response_length(stream_id, verb, head, body.length())
      return {
        response: { head, body: body.to_bytes(), consumed_frames: i + 1, },
        trailers: [],
      }
    }
  }
  raise Stream(stream_id, error_protocol(), "incomplete buffered response")
}

///|
fn check_client_response_length(
  stream_id : Int32,
  verb : @http.Method,
  head : ClientResponseHead,
  body_bytes : Int32,
) -> Unit raise Http2Error {
  if verb is @http.Head ||
    head.status == 204 ||
    head.status == 205 ||
    head.status == 304 {
    return
  }
  let lengths = @http.Headers::new()
  for field in head.fields {
    if field.name == "content-length" {
      lengths.add(field.name, field.value)
    }
  }
  guard !lengths.is_empty() else { return }
  let framing = @http.framing_of(lengths, is_request=false) catch {
    _ =>
      raise Stream(
        stream_id,
        error_protocol(),
        "invalid response Content-Length",
      )
  }
  let expected = match framing {
    @http.Framing::None => 0L
    @http.Framing::Length(length) => length
    _ =>
      raise Stream(
        stream_id,
        error_protocol(),
        "invalid response Content-Length",
      )
  }
  guard body_bytes.to_int64() == expected else {
    raise Stream(
      stream_id,
      error_protocol(),
      "response body length does not match Content-Length",
    )
  }
}
