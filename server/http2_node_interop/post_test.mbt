///|
async test "bounded numeric HTTP/2 POST interoperates with the disposable Node peer" {
  guard @env.get_env_var("SHANHAI_NODE_H2_INTEROP_PORT") is Some(raw) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  let socket = @server.TcpTransport::connect_numeric(
    "127.0.0.1:\{port}",
    timeout_ms=1000,
  )
  let channel : &@server.Transport = socket
  defer channel.close()
  let result = @client.http2_post_once(
    @client.Url::parse("http://catalog.example/books"),
    b"{\"title\":\"Catalog\"}",
    content_type="application/json",
    write=bytes => channel.write_all(bytes),
    read=limit => channel.read_some(max_len=limit),
    max_body_bytes=64,
    timeout_ms=3000,
  )
  assert_eq(result.response.head.status, 201)
  assert_eq(result.response.body, b"created")
}
