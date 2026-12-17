///|
/// Read the initial server SETTINGS frame (RFC 9113 §3.4), returning the
/// ordered entries and number of bytes consumed. Keep the input until a
/// complete frame is available; `None` means more bytes are needed.
/// This checks framing only. The caller still applies settings and sends ACK.
pub fn read_client_peer_settings(
  bytes : BytesView,
) -> (Array[Setting], Int32)? raise FrameError {
  guard bytes.length() >= 9 else { return None }
  match parse_frame(bytes, max_frame_size=default_max_frame_size) {
    Parsed::Incomplete => None
    Parsed::Frame(frame, consumed) => {
      guard frame.header.kind is Settings &&
        frame.header.stream_id == 0 &&
        (frame.header.flags & flag_ack()) == 0 else {
        raise FrameError::Malformed("expected initial server SETTINGS")
      }
      Some((decode_settings(frame.payload), consumed))
    }
  }
}
