///|
priv enum SseAdmissionFrame {
  ConnectionControl
  GracefulNoStream
  Other
}

///|
/// Only called after normal mux dispatch validated the connection frame.
fn sse_admission_frame(frame : @http2.Frame) -> SseAdmissionFrame {
  guard frame.header.stream_id == 0 else { return Other }
  match frame.header.kind {
    Settings | Ping | WindowUpdate => ConnectionControl
    Goaway => {
      let info = @http2.decode_goaway(frame.payload[:]) catch {
        _ => return Other
      }
      if info.error_code == 0 && info.last_stream_id == 0 {
        GracefulNoStream
      } else {
        Other
      }
    }
    _ => Other
  }
}

///|
/// This subscription owns a freshly verified H2 session with no other reader or
/// requester. A zero initial capacity can retire before its first GET exists.
/// Any other frame, available slot or prior stream ends this narrow watch;
/// ordinary admission and error handling then apply, without a replacement.
async fn H2MuxSession::sse_retired_before_first_request(
  self : H2MuxSession,
) -> Bool raise H2MuxError {
  guard self.next_stream == 1 &&
    self.active_streams == 0 &&
    self.streams.is_empty() &&
    self.pending_head_frames is None &&
    self.peer.max_concurrent_streams is Some(0U) else {
    return false
  }
  let mut seen = SseAdmissionFrame::ConnectionControl
  let observe = (frame : @http2.Frame) => seen = sse_admission_frame(frame)
  while seen is ConnectionControl &&
        self.usable() &&
        self.peer.max_concurrent_streams is Some(0U) {
    self.pump_one_frame(after_dispatch=observe)
  }
  seen is GracefulNoStream
}
