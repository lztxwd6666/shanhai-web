///|
/// One client response DATA fragment, before application delivery.
pub struct ClientResponseData {
  stream_id : Int32
  body : Bytes
  /// The full frame payload size, including the pad length and padding.
  /// Charge this to both receive windows (RFC 9113 §6.1).
  flow_control_bytes : Int32
  end_stream : Bool
}

///|
/// Decode a parsed DATA frame for a client-initiated response. The caller
/// owns stream sequencing and applies the flow-control charge before
/// delivering the body. Trailers use a separate field section.
pub fn decode_client_response_data(
  frame : Frame,
) -> ClientResponseData raise FrameError {
  let id = frame.header.stream_id
  guard frame.header.kind is Data && id > 0 && (id & 1) == 1 else {
    raise Malformed("expected DATA on a client-initiated stream")
  }
  let body = payload_after_padding(frame)
  {
    stream_id: id,
    body,
    flow_control_bytes: frame.payload.length(),
    end_stream: (frame.header.flags & flag_end_stream()) != 0,
  }
}
