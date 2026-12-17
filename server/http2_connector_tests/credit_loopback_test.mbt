///|
async fn feed_numeric_credit_frame(
  tcp : @socket.Tcp,
  peer : @http2.Http2Conn,
) -> Unit {
  let wire_head = tcp.read_exactly(9)
  let header = @http2.decode_frame_header(wire_head[:])
  peer.feed(wire_head)
  if header.length > 0 {
    peer.feed(tcp.read_exactly(header.length))
  }
}

///|
async test "owned HTTP/2 opt-in credit receives a 70 KB catalog and closes the peer" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let asset = Bytes::make(70000, b'x')
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let worker = group.spawn(async fn() {
        let tcp = listener.accept()
        defer tcp.close()
        let peer = @http2.Http2Conn::new()
        let preface = @http2.client_preface()
        assert_eq(tcp.read_exactly(preface.length()), preface)
        peer.feed(preface)
        feed_numeric_credit_frame(tcp, peer)
        tcp.write(@http2.server_settings_frame())
        feed_numeric_credit_frame(tcp, peer)
        assert_true(peer.next() is Some(@http2.Event::SettingsAck))
        feed_numeric_credit_frame(tcp, peer)
        assert_true(
          peer.next() is Some(@http2.Event::WindowUpdate(stream_id=0)),
        )
        feed_numeric_credit_frame(tcp, peer)
        guard peer.next() is Some(@http2.Event::Headers(req)) else {
          fail("expected catalog GET")
        }
        assert_eq(req.target, "/assets/catalog.txt")
        assert_eq(req.authority, Some("catalog.example"))
        assert_true(peer.send_credit(req.stream_id) >= asset.length())
        tcp.write(
          @http2.encode_response(
            req.stream_id,
            200,
            [@http2.Field::{ name: "content-length", value: "70000", }],
            asset,
            max_frame_size=16384,
          ),
        )
        let transport : &@server.Transport = tcp
        assert_true(transport.read_some(max_len=1) is None)
      })
      let response = @http2_cleartext.get_once_numeric_with_credit(
        @client.Url::parse("http://catalog.example/assets/catalog.txt"),
        peer=listener.local_addr().to_string(),
        max_body_bytes=70000,
        timeout_ms=1500,
      )
      assert_eq(response.head.status, 200)
      assert_eq(response.body, asset)
      worker.wait()
    })
  })
}
