///|
#borrow(host, ca)
extern "C" fn verified_client_new(
  host : Bytes,
  len : Int32,
  ca : Bytes,
  ca_len : Int32,
  allow_h1 : Int32,
) -> Int64 = "shanhai_tls_verified_client_new"

///|
#borrow(host)
extern "C" fn verified_client_protocol(
  handle : Int64,
  host : Bytes,
  host_len : Int32,
  allow_h1 : Int32,
) -> Int32 = "shanhai_tls_verified_client_protocol"

///|
extern "C" fn verified_client_available(
  custom_root : Int32,
  allow_h1 : Int32,
) -> Int32 = "shanhai_tls_verified_client_available"

///|
extern "C" fn verified_h2_step(handle : Int64) -> Int32 = "shanhai_tls_handshake"

///|
extern "C" fn verified_h2_free(handle : Int64) -> Unit = "shanhai_tls_conn_free"

///|
extern "C" fn verified_h2_shutdown(handle : Int64) -> Int32 = "shanhai_tls_shutdown"

///|
extern "C" fn verified_h2_pending(handle : Int64) -> Int32 = "shanhai_tls_pending"

///|
extern "C" fn verified_h1_read_quiescent(handle : Int64) -> Int32 = "shanhai_tls_read_quiescent"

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
  replenish_response_credit~ : Bool = false,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse {
  guard origin.scheme == "https" else { raise Http2GetOnceError::InvalidOrigin }
  with_verified_client_tls(
    origin.host,
    ca_file,
    write_wire~,
    read_wire~,
    allow_h1=false,
    exchange=(handle, protocol) => {
      guard protocol is H2 else { raise Http2GetOnceError::InvalidOrigin }
      http2_read_once(
        verb,
        origin,
        upload~,
        accept~,
        verified_https=true,
        receive_window=h2_once_large_window,
        max_body_bytes~,
        timeout_ms~,
        replenish_response_credit~,
        decode=(frames, verb, cap) => {
          if replenish_response_credit {
            @http2.Decoder::new().decode_client_buffered_response(
              frames,
              stream_id=1,
              verb~,
              max_frames=h2_buffered_frame_budget(cap),
              max_body_bytes=cap,
            )
          } else {
            h2_once_decode_buffered(frames, verb, cap)
          }
        },
        write=bytes => {
          write_verified_client_tls(handle, bytes, write_wire, read_wire)
        },
        read=limit => {
          read_verified_client_tls(handle, limit, write_wire, read_wire)
        },
      )
    },
  )
}

///|
async fn write_verified_client_tls(
  handle : Int64,
  bytes : Bytes,
  write_wire : async (BytesView) -> Unit,
  read_wire : async (Int32) -> Bytes?,
) -> Unit {
  let mut offset = 0
  while offset < bytes.length() {
    @async.pause()
    let n = verified_h2_write(handle, bytes, offset, bytes.length() - offset)
    let flushed = flush_verified_h2(handle, write_wire)
    match n {
      -1 => feed_verified_h2(handle, read_wire)
      -2 if flushed => ()
      n if n > 0 => offset += n
      _ => raise Http2GetOnceError::IoFailed
    }
  }
}

///|
async fn read_verified_client_tls(
  handle : Int64,
  limit : Int32,
  write_wire : async (BytesView) -> Unit,
  read_wire : async (Int32) -> Bytes?,
  allow_unnotified_eof~ : Bool = false,
) -> Bytes? {
  let buf = Bytes::make(limit, b'\x00')
  for ;; {
    @async.pause()
    let n = verified_h2_read(handle, buf, limit)
    let flushed = flush_verified_h2(handle, write_wire)
    match n {
      -1 =>
        if allow_unnotified_eof {
          guard read_wire(16384) is Some(data) else { return None }
          guard !data.is_empty() &&
            data.length() <= 16384 &&
            verified_h2_feed(handle, data, 0, data.length()) == data.length() else {
            raise Http2GetOnceError::IoFailed
          }
        } else {
          feed_verified_h2(handle, read_wire)
        }
      -2 if flushed => ()
      -3 => return None
      n if n > 0 => return Some(buf[:n].to_owned())
      _ => raise Http2GetOnceError::IoFailed
    }
  }
}

///|
priv enum VerifiedClientProtocol {
  H1
  H2
}

///|
/// Own one verified connection through handshake, protocol exchange and close.
/// Dispatch happens only after certificate verification and ALPN selection.
async fn[T] with_verified_client_tls(
  hostname : String,
  ca_file : String,
  write_wire~ : async (BytesView) -> Unit,
  read_wire~ : async (Int32) -> Bytes?,
  allow_h1~ : Bool,
  exchange~ : async (Int64, VerifiedClientProtocol) -> T,
) -> T {
  let (handle, protocol) = open_verified_client_tls(
    hostname,
    ca_file,
    write_wire~,
    read_wire~,
    allow_h1~,
  )
  defer verified_h2_free(handle)
  let result = exchange(handle, protocol)
  ignore(verified_h2_shutdown(handle))
  ignore(flush_verified_h2(handle, write_wire))
  result
}

///|
/// On success, transfer ownership of the verified handle to the caller.
async fn open_verified_client_tls(
  hostname : String,
  ca_file : String,
  write_wire~ : async (BytesView) -> Unit,
  read_wire~ : async (Int32) -> Bytes?,
  allow_h1~ : Bool,
) -> (Int64, VerifiedClientProtocol) {
  let dual_offer = if allow_h1 { 1 } else { 0 }
  guard @provider.available() &&
    verified_client_available(
      if ca_file.is_empty() {
        0
      } else {
        1
      },
      dual_offer,
    ) ==
    1 else {
    raise Http2GetOnceError::IoFailed
  }
  let host = @utf8.encode(hostname)
  let ca = @utf8.encode(ca_file)
  let handle = verified_client_new(
    host,
    host.length(),
    ca,
    ca.length(),
    if allow_h1 {
      1
    } else {
      0
    },
  )
  guard handle != 0L else { raise Http2GetOnceError::InvalidOrigin }
  let mut adopted = false
  defer (if !adopted { verified_h2_free(handle) })
  for ;; {
    @async.pause()
    let step = verified_h2_step(handle)
    let flushed = flush_verified_h2(handle, write_wire)
    match step {
      0 => {
        let protocol = match
          verified_client_protocol(handle, host, host.length(), dual_offer) {
          2 => VerifiedClientProtocol::H2
          1 if allow_h1 => VerifiedClientProtocol::H1
          _ => raise Http2GetOnceError::InvalidOrigin
        }
        if @async.is_being_cancelled() {
          @async.pause()
        }
        adopted = true
        return (handle, protocol)
      }
      2 => feed_verified_h2(handle, read_wire)
      3 if flushed => ()
      _ => raise Http2GetOnceError::InvalidOrigin
    }
  }
}
