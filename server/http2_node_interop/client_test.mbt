///|
async test "detailed numeric GET interoperates with the disposable Node peer" {
  guard @env.get_env_var("SHANHAI_NODE_H2_INTEROP_PORT") is Some(raw) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  let result = @http2_cleartext.get_once_numeric_detailed(
    @client.Url::parse("http://catalog.example/assets/catalog.txt?sort=title"),
    peer="127.0.0.1:\{port}",
    max_body_bytes=70000,
    timeout_ms=3000,
    receive_window=@client.LargerWindow,
  )
  assert_eq(result.response.head.status, 200)
  assert_eq(result.response.body, Bytes::make(70000, b'x'))
  assert_eq(result.trailers.map(f => (f.name, f.value)), [
    ("server-timing", "catalog;dur=12"),
  ])
}
