///|
test "WebSocket client opening key is canonical base64 of sixteen bytes" {
  guard generate_client_key() is Some(key) else {
    fail("platform entropy unavailable")
  }
  let bytes = @base64.decode(key)
  assert_eq(bytes.length(), 16)
  assert_eq(key.length(), 24)
  assert_true(key.has_suffix("=="))
  assert_eq(key, @base64.encode(bytes, padding=true))
}
