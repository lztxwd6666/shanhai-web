///|
async test "raw TCP Transport bounded reads preserve the remaining buffered bytes" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let client = @socket.Tcp::connect(listener.local_addr())
  defer client.close()
  let peer = listener.accept()
  defer peer.close()
  @async.with_timeout(1500, () => {
    client.write(b"catalog")
    client.close()
    // This ensures the normal small payload is coalesced in the socket
    // reader before a bounded Transport read asks for only part of it.
    ignore(peer.peek_at_least(7))
    let raw : &Transport = peer
    assert_eq(raw.read_some(max_len=2), Some(b"ca"))
    assert_eq(raw.read_some(max_len=3), Some(b"tal"))
    assert_eq(raw.read_some(max_len=0), Some(b""))
    assert_eq(raw.read_some(max_len=2), Some(b"og"))
    assert_eq(raw.read_some(max_len=2), None)
  })
}

///|
fn raw_tcp_h2_request() -> Bytes {
  let wire = @buffer.Buffer()
  wire.write_bytesview(@http2.client_start_bytes())
  @http2.encode_frame(
    wire,
    Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    @http2.encode_fields([
      { name: ":method", value: "GET", },
      { name: ":scheme", value: "http", },
      { name: ":authority", value: "localhost", },
      { name: ":path", value: "/catalog", },
    ]),
  )
  wire.to_bytes()
}

///|
async fn serve_raw_sniffed_catalog(
  peer : @socket.Tcp,
  buffered : Int32,
) -> Unit {
  defer peer.close()
  // Use ordinary buffered input, not a caller-created pushback wrapper.
  // The public sniffer asks the raw transport for at most 24 preface bytes.
  ignore(peer.peek_at_least(buffered))
  let raw : &Transport = peer
  let (is_h2, prefix) = sniff_h2(raw)
  assert_true(is_h2)
  assert_eq(prefix, @http2.client_preface())
  let app = @web.App::new().try_get("/catalog", _ => {
    @web.Response::text("books")
  })
  serve_h2_with_prefix(app, raw, prefix)
}

///|
async fn verify_raw_tcp_h2_receipt(client : @socket.Tcp) -> Unit {
  let body = @buffer.Buffer()
  let mut status : String? = None
  for _ in 0..<12 {
    let header = @http2.decode_frame_header(client.read_exactly(9)[:])
    let payload = client.read_exactly(header.length)
    if header.kind is Settings && (header.flags & @http2.flag_ack()) == 0 {
      client.write(@http2.settings_ack_frame())
    }
    if header.stream_id == 1 && header.kind is Headers {
      let decoded = @http2.Decoder::new().decode(payload)
      for field in decoded {
        if field.name == ":status" {
          status = Some(field.value)
        }
      }
    }
    if header.stream_id == 1 && header.kind is Data {
      body.write_bytesview(payload)
      if (header.flags & @http2.flag_end_stream()) != 0 {
        assert_eq(status, Some("200"))
        assert_eq(body.to_bytes(), b"books")
        return
      }
    }
  }
  fail("catalog response did not finish")
}

///|
async test "caller-owned raw TCP sniffer preserves coalesced h2 request and completes a receipt" {
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let request = raw_tcp_h2_request()
  @async.with_timeout(2500, () => {
    @async.with_task_group(group => {
      let serving = group.spawn(() => {
        let peer = listener.accept()
        serve_raw_sniffed_catalog(peer, request.length())
      })
      let client = @socket.Tcp::connect(listener.local_addr())
      defer client.close()
      client.write(request)
      verify_raw_tcp_h2_receipt(client)
      client.close()
      serving.wait()
    })
  })
}

///|
let raw_tcp_h2_curl_peer : String =
  #|import subprocess
  #|import sys
  #|
  #|result = subprocess.run(
  #|    ["curl", "--disable", "--noproxy", "*", "--silent", "--show-error",
  #|     "--http2-prior-knowledge", "--max-time", "3",
  #|     "--write-out", "\n%{http_version} %{response_code}",
  #|     "http://" + sys.argv[1] + "/catalog"],
  #|    capture_output=True, check=True, timeout=4,
  #|)
  #|assert result.stdout == b"books\n2 200", result.stdout
  #|print("caller-owned raw TCP sniff: independent HTTP/2 GET 200, exact books")

///|
async test "independent h2 curl on caller-owned raw TCP sniffed connection" {
  guard @env.get_env_var("SHANHAI_RAW_TCP_INTEROP") is Some("1") else { return }
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(5000, () => {
    @async.with_task_group(group => {
      let serving = group.spawn(() => {
        let peer = listener.accept()
        // A normal h2c client starts with the preface and a SETTINGS frame.
        // Buffer at least the preface and the next frame's nine-byte head.
        serve_raw_sniffed_catalog(peer, 33)
      })
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", raw_tcp_h2_curl_peer, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
      serving.wait()
    })
  })
}
