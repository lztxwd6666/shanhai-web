///|
#borrow(host, ca)
extern "C" fn verified_h2_new(
  host : Bytes,
  len : Int32,
  ca : Bytes,
  ca_len : Int32,
) -> Int64 = "shanhai_tls_verified_h2_new"

///|
extern "C" fn verified_h2_ready(handle : Int64) -> Int32 = "shanhai_tls_verified_h2_ready"

///|
extern "C" fn verified_h2_step(handle : Int64) -> Int32 = "shanhai_tls_handshake"

///|
extern "C" fn verified_h2_free(handle : Int64) -> Unit = "shanhai_tls_conn_free"

///|
extern "C" fn verified_h2_shutdown(handle : Int64) -> Int32 = "shanhai_tls_shutdown"

///|
extern "C" fn verified_h2_pending(handle : Int64) -> Int32 = "shanhai_tls_pending"

///|
#borrow(buf)
extern "C" fn verified_h2_drain(
  handle : Int64,
  buf : Bytes,
  len : Int32,
) -> Int32 = "shanhai_tls_drain"

///|
#borrow(buf)
extern "C" fn verified_h2_feed(
  handle : Int64,
  buf : Bytes,
  start : Int32,
  len : Int32,
) -> Int32 = "shanhai_tls_feed"

///|
#borrow(buf)
extern "C" fn verified_h2_read(
  handle : Int64,
  buf : Bytes,
  len : Int32,
) -> Int32 = "shanhai_tls_read"

///|
#borrow(buf)
extern "C" fn verified_h2_write(
  handle : Int64,
  buf : Bytes,
  start : Int32,
  len : Int32,
) -> Int32 = "shanhai_tls_write"

///|
async fn flush_verified_h2(
  handle : Int64,
  channel : &@server.Transport,
) -> Bool {
  let mut flushed = false
  while verified_h2_pending(handle) > 0 {
    let n = verified_h2_pending(handle).min(16384)
    let buf = Bytes::make(n, b'\x00')
    let used = verified_h2_drain(handle, buf, n)
    guard used > 0 && used <= n else { fail("TLS drain failed") }
    channel.write_all(buf[:used])
    flushed = true
  }
  flushed
}

///|
async fn feed_verified_h2(handle : Int64, channel : &@server.Transport) -> Unit {
  @async.pause()
  guard channel.read_some(max_len=16384) is Some(data) && !data.is_empty() else {
    fail("TLS peer closed before a complete message")
  }
  guard verified_h2_feed(handle, data, 0, data.length()) == data.length() else {
    fail("TLS feed failed")
  }
}

///|
// Private proof path only: there is no public HTTPS callback or default change.
async fn verified_h2_interop_get(
  origin : Url,
  ca_file : String,
  channel : &@server.Transport,
) -> @http2.ClientBufferedResponse {
  guard origin.scheme == "https" && origin.host == "localhost" else {
    fail("the proof only accepts its localhost DNS fixture")
  }
  assert_true(@provider.available())
  let host = @utf8.encode(origin.host)
  let ca = @utf8.encode(ca_file)
  let handle = verified_h2_new(host, host.length(), ca, ca.length())
  guard handle != 0L else { fail("verified TLS client setup failed") }
  defer verified_h2_free(handle)
  for ;; {
    @async.pause()
    let step = verified_h2_step(handle)
    let flushed = flush_verified_h2(handle, channel)
    match step {
      0 => {
        // The TLS 1.3 fixture must exercise the final-flight drain.
        assert_true(flushed)
        guard verified_h2_ready(handle) == 1 else {
          fail("verified h2 was not negotiated")
        }
        break
      }
      2 => feed_verified_h2(handle, channel)
      3 if flushed => ()
      _ => fail("verified TLS handshake failed")
    }
  }
  let response = http2_read_once(
    Get,
    origin,
    verified_https=true,
    receive_window=h2_once_default_window,
    max_body_bytes=5,
    timeout_ms=3000,
    decode=h2_once_decode_buffered,
    write=async fn(bytes) {
      let mut offset = 0
      while offset < bytes.length() {
        @async.pause()
        let n = verified_h2_write(
          handle,
          bytes,
          offset,
          bytes.length() - offset,
        )
        let flushed = flush_verified_h2(handle, channel)
        match n {
          -1 => feed_verified_h2(handle, channel)
          -2 if flushed => ()
          n if n > 0 => offset += n
          _ => fail("TLS application write failed")
        }
      }
    },
    read=async fn(limit) {
      let buf = Bytes::make(limit, b'\x00')
      for ;; {
        @async.pause()
        let n = verified_h2_read(handle, buf, limit)
        let flushed = flush_verified_h2(handle, channel)
        match n {
          -1 => feed_verified_h2(handle, channel)
          -2 if flushed => ()
          -3 => return None
          n if n > 0 => return Some(buf[:n].to_owned())
          _ => fail("TLS application read failed")
        }
      }
    },
  )
  ignore(verified_h2_shutdown(handle))
  ignore(flush_verified_h2(handle, channel))
  response
}

///|
async test "private verified HTTPS HTTP/2 path interoperates with Node" {
  guard @env.get_env_var("SHANHAI_H2_TLS_PROOF_PORT") is Some(raw) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  @async.with_timeout(4000, async fn() {
    let tcp = @server.TcpTransport::connect_numeric(
      "127.0.0.1:\{port}",
      timeout_ms=1000,
    )
    let channel : &@server.Transport = tcp
    defer channel.close()
    let result = verified_h2_interop_get(
      Url::parse("https://localhost/catalog"),
      ca,
      channel,
    )
    assert_eq(result.head.status, 200)
    assert_eq(result.body, b"books")
  })
}
