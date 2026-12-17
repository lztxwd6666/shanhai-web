///|
async fn feed_numeric_detailed_frame(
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
async test "owned HTTP/2 detailed GET returns a 70 KB catalog with trailers" {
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
        feed_numeric_detailed_frame(tcp, peer)
        tcp.write(@http2.server_settings_frame())
        feed_numeric_detailed_frame(tcp, peer)
        assert_true(peer.next() is Some(@http2.Event::SettingsAck))
        feed_numeric_detailed_frame(tcp, peer)
        assert_true(
          peer.next() is Some(@http2.Event::WindowUpdate(stream_id=0)),
        )
        feed_numeric_detailed_frame(tcp, peer)
        guard peer.next() is Some(@http2.Event::Headers(req)) else {
          fail("expected catalog GET")
        }
        assert_eq(req.target, "/assets/catalog.txt")
        assert_eq(req.authority, Some("catalog.example"))
        assert_true(peer.send_credit(req.stream_id) >= asset.length())
        tcp.write(
          @http2.encode_headers(
            req.stream_id,
            200,
            [
              @http2.Field::{ name: "content-length", value: "70000", },
              { name: "trailer", value: "server-timing", },
            ],
            end_stream=false,
          ),
        )
        for offset = 0; offset < asset.length(); {
          let end = if offset + 16384 < asset.length() {
            offset + 16384
          } else {
            asset.length()
          }
          tcp.write(
            @http2.encode_data(
              req.stream_id,
              asset[offset:end],
              end_stream=false,
            ),
          )
          continue end
        }
        let trailers = @buffer.Buffer()
        @http2.encode_frame(
          trailers,
          Headers,
          @http2.flag_end_stream() | @http2.flag_end_headers(),
          req.stream_id,
          @http2.encode_fields([
            @http2.Field::{ name: "server-timing", value: "catalog;dur=12", },
          ]),
        )
        tcp.write(trailers.to_bytes())
        let transport : &@server.Transport = tcp
        assert_true(transport.read_some(max_len=1) is None)
      })
      let response = @http2_cleartext.get_once_numeric_detailed(
        @client.Url::parse("http://catalog.example/assets/catalog.txt"),
        peer=listener.local_addr().to_string(),
        max_body_bytes=70000,
        receive_window=@client.LargerWindow,
        timeout_ms=1500,
      )
      assert_eq(response.response.head.status, 200)
      assert_eq(response.response.body, asset)
      assert_eq(response.trailers.map(field => (field.name, field.value)), [
        ("server-timing", "catalog;dur=12"),
      ])
      worker.wait()
    })
  })
}
