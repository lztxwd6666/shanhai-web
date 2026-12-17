///|
async fn verify_owned_http2_connector(head_only : Bool) -> Unit {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let peer = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        let start = @http2.client_start_bytes()
        assert_eq(tcp.read_exactly(start.length()), start)
        tcp.write(@http2.server_settings_frame())
        let ack = @http2.settings_ack_frame()
        assert_eq(tcp.read_exactly(ack.length()), ack)
        let head = @http2.decode_frame_header(tcp.read_exactly(9)[:])
        let server = @http2.Http2Conn::new()
        server.feed(start)
        let frame = @buffer.Buffer()
        @http2.encode_frame(
          frame,
          head.kind,
          head.flags,
          head.stream_id,
          tcp.read_exactly(head.length),
        )
        server.feed(frame.to_bytes())
        guard server.next() is Some(@http2.Event::Headers(req)) else {
          fail("expected a catalog request")
        }
        assert_eq(req.verb, if head_only { "HEAD" } else { "GET" })
        assert_eq(req.authority, Some("catalog.example"))
        assert_eq(req.target, "/books?sort=title")
        if head_only {
          tcp.write(
            @http2.encode_headers(
              1,
              200,
              [@http2.Field::{ name: "content-length", value: "5", }],
              end_stream=true,
            ),
          )
        } else {
          tcp.write(
            @http2.encode_response(1, 200, [], b"books", max_frame_size=16384),
          )
        }
        let transport : &@server.Transport = tcp
        assert_true(transport.read_some(max_len=1) is None)
      })
      let origin = @client.Url::parse("http://catalog.example/books?sort=title")
      let response = if head_only {
        @http2_cleartext.head_once_numeric(
          origin,
          peer=address,
          timeout_ms=1500,
        )
      } else {
        @http2_cleartext.get_once_numeric(
          origin,
          peer=address,
          max_body_bytes=5,
          timeout_ms=1500,
        )
      }
      assert_eq(response.head.status, 200)
      if head_only {
        assert_eq(response.head.fields.map(f => (f.name, f.value)), [
          ("content-length", "5"),
        ])
        assert_eq(response.body, b"")
      } else {
        assert_eq(response.body, b"books")
      }
      peer.wait()
    })
  })
}

///|
async test "owned HTTP/2 GET uses one explicit loopback peer and closes it" {
  verify_owned_http2_connector(false)
}

///|
async test "owned HTTP/2 HEAD preserves representation length and closes its peer" {
  verify_owned_http2_connector(true)
}

///|
async test "owned HTTP/2 GET rejects a nonnumeric peer without DNS" {
  let result = try {
    ignore(
      @http2_cleartext.get_once_numeric(
        @client.Url::parse("http://catalog.example/books"),
        peer="catalog.example:8080",
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    @http2_cleartext.Http2NumericGetError::Connect(
      @server.TcpConnectError::BadEndpoint,
    ) => true
    _ => false
  }
  assert_true(result)
}
