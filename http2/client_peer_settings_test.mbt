///|
test "client reads the server initial settings frame" {
  let wire = server_settings_frame()
  assert_true(read_client_peer_settings(wire[:8]) is None)
  guard read_client_peer_settings(wire[:]) is Some((settings, consumed)) else {
    fail("expected complete settings")
  }
  assert_eq(consumed, wire.length())
  assert_eq(
    settings.map(s => (s.id, s.value)),
    server_settings().map(s => (s.id, s.value)),
  )
}

///|
test "client reads an empty server preface without consuming the next frame" {
  let wire = b"\x00\x00\x00\x04\x00\x00\x00\x00\x00\x00\x00\x00\x04\x01\x00\x00\x00\x00"
  assert_true(read_client_peer_settings(wire[:]) is Some(([], 9)))
}
