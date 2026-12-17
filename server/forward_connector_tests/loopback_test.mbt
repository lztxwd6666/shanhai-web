///|
async test "one explicit forward GET uses only the disposable numeric TCP proxy" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let authority = listener.local_addr().to_string()
  let proxy = @client.HttpForwardProxy::parse("http://" + authority)
  let expected = b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n"
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let peer = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        let request = tcp.read_exactly(expected.length())
        assert_eq(request, expected)
        tcp.write(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello")
      })
      let result = @http_forward.exchange_owned(
        proxy,
        @client.Get,
        "http://catalog.test/items",
        acquire=async fn(selected) {
          assert_eq(selected, authority)
          @server.TcpTransport::connect_numeric(
            selected,
            default_port=80,
            timeout_ms=500,
          )
        },
        max_body_bytes=5,
        timeout_ms=1000,
      )
      assert_eq(result.head.status, 200)
      assert_eq(result.body, b"hello")
      assert_eq(result.unread, b"")
      peer.wait()
    })
  })
}
