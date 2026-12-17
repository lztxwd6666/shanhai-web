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

///|
async test "Client GET and HEAD go to the configured proxy in absolute form" {
  for
    (verb, expected, body) in [
      (
        "GET", b"GET http://catalog.test:8080/items?sort=title HTTP/1.1\r\nHost: catalog.test:8080\r\n\r\n",
        b"books",
      ),
      (
        "HEAD", b"HEAD http://catalog.test:8080/items?sort=title HTTP/1.1\r\nHost: catalog.test:8080\r\n\r\n",
        b"",
      ),
    ] {
    let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
    defer listener.close()
    let proxy = @client.HttpForwardProxy::parse(
      "http://" + listener.local_addr().to_string(),
    )
    @async.with_timeout(2000, async fn() {
      @async.with_task_group(group => {
        let peer = group.spawn(async fn() {
          let tcp = listener.accept()
          defer tcp.close()
          assert_eq(tcp.read_exactly(expected.length()), expected)
          tcp.write(
            b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\n" +
            body,
          )
          assert_eq(tcp.read(), None)
        })
        let client = @client.Client::new()
          .timeout_ms(1000)
          .max_body_bytes(body.length().to_int64())
        let response = client.send_http_via_proxy(
          @client.Request::new(
            verb~,
            url="http://catalog.test:8080/items?sort=title#details",
          ),
          proxy~,
        )
        assert_eq(response.status, 200)
        assert_eq(response.header("content-length"), Some("5"))
        assert_eq(response.header("content-type"), Some("text/plain"))
        assert_eq(response.body, body)
        assert_eq(response.url, "http://catalog.test:8080/items?sort=title")
        assert_eq(client.pool_size(), 0)
        peer.wait()
      })
    })
  }
}

///|
async test "Client proxy response cap rejects the declared body and closes without waiting for it" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let proxy = @client.HttpForwardProxy::parse(
    "http://" + listener.local_addr().to_string(),
  )
  let expected = b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n"
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let peer = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        assert_eq(tcp.read_exactly(expected.length()), expected)
        tcp.write(b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\n")
        assert_eq(tcp.read(), None)
      })
      let refused = try {
        let client = @client.Client::new().timeout_ms(1000).max_body_bytes(5L)
        ignore(
          client.send_http_via_proxy(
            @client.Request::new(verb="GET", url="http://catalog.test/items"),
            proxy~,
          ),
        )
        false
      } catch {
        @client.ClientError::BodyTooLarge(5L) => true
        _ => false
      }
      assert_true(refused)
      peer.wait()
    })
  })
}

///|
async test "Client decodes an ordinary chunked proxy body and discards trailers" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let proxy = @client.HttpForwardProxy::parse(
    "http://" + listener.local_addr().to_string(),
  )
  let expected = b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n"
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let peer = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        assert_eq(tcp.read_exactly(expected.length()), expected)
        tcp.write(
          b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nTrailer: Catalog-Status\r\n\r\n3\r\nbo",
        )
        @async.pause()
        tcp.write(b"o\r\n2\r\nks\r\n0\r\nCatalog-Status: complete\r\n\r\n")
        assert_eq(tcp.read(), None)
      })
      let response = @client.Client::new()
        .timeout_ms(1000)
        .max_body_bytes(5L)
        .send_http_via_proxy(
          @client.Request::new(verb="GET", url="http://catalog.test/items"),
          proxy~,
        )
      assert_eq(response.status, 200)
      assert_eq(response.body, b"books")
      assert_eq(response.header("content-type"), Some("text/plain"))
      assert_eq(response.header("transfer-encoding"), None)
      assert_eq(response.header("trailer"), None)
      assert_eq(response.header("catalog-status"), None)
      peer.wait()
    })
  })
}

///|
async test "Client applies the proxy cap across chunks before reading the remaining data" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let proxy = @client.HttpForwardProxy::parse(
    "http://" + listener.local_addr().to_string(),
  )
  let expected = b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n"
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let peer = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        assert_eq(tcp.read_exactly(expected.length()), expected)
        tcp.write(
          b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nboo\r\n2\r\n",
        )
        assert_eq(tcp.read(), None)
      })
      let refused = try {
        ignore(
          @client.Client::new()
          .timeout_ms(1000)
          .max_body_bytes(4L)
          .send_http_via_proxy(
            @client.Request::new(verb="GET", url="http://catalog.test/items"),
            proxy~,
          ),
        )
        false
      } catch {
        @client.ClientError::BodyTooLarge(4L) => true
        _ => false
      }
      assert_true(refused)
      peer.wait()
    })
  })
}
