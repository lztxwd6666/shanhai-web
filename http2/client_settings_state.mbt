///|
/// Server SETTINGS observed by an HTTP/2 client. Unadvertised concurrency
/// and field-section limits are None. The other fields start at RFC defaults.
pub struct ClientPeerSettings {
  header_table_size : UInt32
  max_concurrent_streams : UInt32?
  initial_window_size : Int32
  max_frame_size : Int32
  max_header_list_size : UInt32?
}

///|
/// Start with the peer defaults before receiving server SETTINGS.
pub fn ClientPeerSettings::new() -> ClientPeerSettings {
  {
    header_table_size: 4096U,
    max_concurrent_streams: None,
    initial_window_size: 65535,
    max_frame_size: default_max_frame_size,
    max_header_list_size: None,
  }
}

///|
/// Apply one server SETTINGS payload in wire order (RFC 9113 §6.5).
/// This is a pure snapshot transition. The connection driver must update
/// existing stream windows and encoder state before acknowledging SETTINGS.
pub fn ClientPeerSettings::apply(
  self : ClientPeerSettings,
  entries : Array[Setting],
) -> ClientPeerSettings raise Http2Error {
  let mut next = self
  for setting in entries {
    let value = setting.value
    let unsigned = value.reinterpret_as_uint()
    next = match setting.id {
      0x1 => { ..next, header_table_size: unsigned, }
      0x2 => {
        guard value == 0 else {
          raise Connection(
            error_protocol(),
            "server SETTINGS_ENABLE_PUSH must be zero",
          )
        }
        next
      }
      0x3 => { ..next, max_concurrent_streams: Some(unsigned), }
      0x4 => {
        guard value >= 0 else {
          raise Connection(
            error_flow_control(),
            "bad SETTINGS_INITIAL_WINDOW_SIZE",
          )
        }
        { ..next, initial_window_size: value, }
      }
      0x5 => {
        guard value >= default_max_frame_size && value <= max_frame_size_limit else {
          raise Connection(error_protocol(), "bad SETTINGS_MAX_FRAME_SIZE")
        }
        { ..next, max_frame_size: value, }
      }
      0x6 => { ..next, max_header_list_size: Some(unsigned), }
      _ => next
    }
  }
  next
}
