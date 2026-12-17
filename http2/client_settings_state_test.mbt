///|
test "client peer settings apply in order and preserve omitted values" {
  let initial = ClientPeerSettings::new()
  assert_eq(initial.header_table_size, 4096U)
  assert_eq(initial.initial_window_size, 65535)
  assert_eq(initial.max_frame_size, 16384)
  assert_eq(initial.max_concurrent_streams, None)
  assert_eq(initial.max_header_list_size, None)
  let negotiated = initial.apply(server_settings())
  assert_eq(negotiated.max_concurrent_streams, Some(100U))
  let updated = negotiated.apply([
    { id: setting_initial_window_size(), value: 32768, },
    { id: setting_max_frame_size(), value: 32768, },
    { id: setting_max_frame_size(), value: 65536, },
    { id: 64000, value: 1, },
  ])
  assert_eq(updated.initial_window_size, 32768)
  assert_eq(updated.max_frame_size, 65536)
  assert_eq(updated.max_concurrent_streams, Some(100U))
  assert_eq(negotiated.max_frame_size, 16384)
}
