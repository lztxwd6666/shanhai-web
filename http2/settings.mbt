///|
/// The `SETTINGS` the server advertises.
pub fn server_settings() -> Array[Setting] {
  [
    { id: setting_max_concurrent_streams(), value: 100, },
    { id: setting_initial_window_size(), value: 65535, },
    { id: setting_max_frame_size(), value: default_max_frame_size, },
    { id: setting_enable_push(), value: 0, },
    { id: setting_max_header_list_size(), value: max_header_list_size, },
  ]
}

///|
fn Http2Conn::on_settings(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  if frame.header.stream_id != 0 {
    raise Connection(error_protocol(), "SETTINGS on a stream")
  }
  if (frame.header.flags & flag_ack()) != 0 {
    guard frame.payload.length() == 0 else {
      raise Connection(error_frame_size(), "SETTINGS ACK with a payload")
    }
    return Some(Event::SettingsAck)
  }
  let settings = decode_settings(frame.payload) catch {
    _ => raise Connection(error_frame_size(), "SETTINGS payload")
  }
  for s in settings {
    if s.id == 0x2 {
      // A client can send ENABLE_PUSH with 0 or 1 (RFC 9113 §6.5.2).
      // This server accepts either value; it does not
      // push either way, so the value changes nothing here.
      if s.value != 0 && s.value != 1 {
        raise Connection(error_protocol(), "ENABLE_PUSH must be 0 or 1")
      }
    } else if s.id == 0x3 {
      // SETTINGS_MAX_CONCURRENT_STREAMS from the peer limits the streams *we*
      // may initiate. A server initiates none (no push here), so it must not
      // overwrite the limit it advertises and enforces on inbound streams.
      ()
    } else if s.id == 0x4 {
      // A change to the initial window applies to every open stream as a
      // delta, which is how a shrinking window is allowed.
      if s.value < 0 {
        raise Connection(error_flow_control(), "negative initial window")
      }
      let delta = s.value.to_int64() - self.initial_send_window
      self.initial_send_window = s.value.to_int64()
      // `values()` yields copies; collect the ids and write each one back.
      let ids = []
      for id, _ in self.streams {
        ids.push(id)
      }
      for id in ids {
        match self.streams.get(id) {
          Some(stream) => {
            stream.send_window = stream.send_window + delta
            self.streams[id] = stream
          }
          None => ()
        }
      }
    } else if s.id == 0x5 {
      if s.value < default_max_frame_size || s.value > max_frame_size_limit {
        raise Connection(error_protocol(), "bad SETTINGS_MAX_FRAME_SIZE")
      }
      self.max_frame_size = s.value
    }
  }
  None
}
