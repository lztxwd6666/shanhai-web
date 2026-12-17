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
  write_wire : async (BytesView) -> Unit,
) -> Bool {
  let mut flushed = false
  while verified_h2_pending(handle) > 0 {
    let n = verified_h2_pending(handle).min(16384)
    let buf = Bytes::make(n, b'\x00')
    let used = verified_h2_drain(handle, buf, n)
    guard used > 0 && used <= n else { raise Http2GetOnceError::IoFailed }
    write_wire(buf[:used])
    flushed = true
  }
  flushed
}

///|
async fn feed_verified_h2(
  handle : Int64,
  read_wire : async (Int32) -> Bytes?,
) -> Unit {
  @async.pause()
  guard read_wire(16384) is Some(data) &&
    !data.is_empty() &&
    data.length() <= 16384 else {
    raise Http2GetOnceError::IoFailed
  }
  guard verified_h2_feed(handle, data, 0, data.length()) == data.length() else {
    raise Http2GetOnceError::IoFailed
  }
}

///|
// Private exchange. The caller owns the raw stream and the outer deadline.
async fn verified_h2_send_over_wire(
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  ca_file : String,
  write_wire~ : async (BytesView) -> Unit,
  read_wire~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse {
  guard origin.scheme == "https" else { raise Http2GetOnceError::InvalidOrigin }
  guard @provider.available() else { raise Http2GetOnceError::IoFailed }
  let host = @utf8.encode(origin.host)
  let ca = @utf8.encode(ca_file)
  let handle = verified_h2_new(host, host.length(), ca, ca.length())
  guard handle != 0L else { raise Http2GetOnceError::InvalidOrigin }
  defer verified_h2_free(handle)
  for ;; {
    @async.pause()
    let step = verified_h2_step(handle)
    let flushed = flush_verified_h2(handle, write_wire)
    match step {
      0 => {
        guard verified_h2_ready(handle) == 1 else {
          raise Http2GetOnceError::InvalidOrigin
        }
        break
      }
      2 => feed_verified_h2(handle, read_wire)
      3 if flushed => ()
      _ => raise Http2GetOnceError::InvalidOrigin
    }
  }
  let response = http2_read_once(
    verb,
    origin,
    upload~,
    accept~,
    verified_https=true,
    receive_window=h2_once_large_window,
    max_body_bytes~,
    timeout_ms~,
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
        let flushed = flush_verified_h2(handle, write_wire)
        match n {
          -1 => feed_verified_h2(handle, read_wire)
          -2 if flushed => ()
          n if n > 0 => offset += n
          _ => raise Http2GetOnceError::IoFailed
        }
      }
    },
    read=async fn(limit) {
      let buf = Bytes::make(limit, b'\x00')
      for ;; {
        @async.pause()
        let n = verified_h2_read(handle, buf, limit)
        let flushed = flush_verified_h2(handle, write_wire)
        match n {
          -1 => feed_verified_h2(handle, read_wire)
          -2 if flushed => ()
          -3 => return None
          n if n > 0 => return Some(buf[:n].to_owned())
          _ => raise Http2GetOnceError::IoFailed
        }
      }
    },
  )
  ignore(verified_h2_shutdown(handle))
  ignore(flush_verified_h2(handle, write_wire))
  response
}
