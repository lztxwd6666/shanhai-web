///|
/// Open only the explicitly selected cleartext origin, never a proxy.
async fn connect_plain_upload(
  url : Url,
  timeout_ms : Int32,
) -> @server.TcpTransport raise ClientError {
  try {
    if url.host.has_prefix("[") {
      @server.TcpTransport::connect_numeric(
        url.authority,
        default_port=80,
        timeout_ms~,
      )
    } else {
      @server.TcpTransport::connect_host(
        url.host,
        port=url.port.to_uint16(),
        timeout_ms~,
      )
    }
  } catch {
    @server.TcpConnectError::Timeout => raise ClientError::Timeout
    _ => raise ClientError::Connect("cannot connect to HTTP upload origin")
  }
}

///|
/// One ordered writer and one response reader, with no TLS state involved.
/// Only grant a pull after the preceding head or chunk has been written.
async fn h1_plain_upload_drive(
  lanes : H1RawLanes,
  head : Bytes,
  content_length : Int64,
  max_body_bytes : Int32,
  stop_producer : () -> Unit,
) -> HttpForwardExchangeResult {
  let parser = H1PumpResponseHead::new()
  let mut remaining = content_length
  guard lanes.offer(head) else {
    raise ClientError::Io("cannot send upload head")
  }
  ignore(lanes.request_read())
  for ;; {
    match lanes.next() {
      H1WireAcknowledged => if remaining > 0L { ignore(lanes.request_chunk()) }
      H1ProducerChunk(chunk) => {
        guard chunk is Some(bytes) &&
          bytes.length().to_int64() <= remaining &&
          lanes.offer(bytes) else {
          raise ClientError::Io("invalid streaming upload chunk")
        }
        remaining -= bytes.length().to_int64()
      }
      H1WireBytes(bytes) =>
        if parser.feed(lanes, bytes[:]) is Some((response_head, already)) {
          stop_producer()
          let mut pending = b""[:]
          let read = async fn(limit : Int32) -> Bytes? {
            for ;; {
              if !pending.is_empty() {
                let n = limit.min(pending.length())
                let chunk = pending[:n].to_owned()
                pending = pending[n:]
                return Some(chunk)
              }
              ignore(lanes.request_read())
              match lanes.next() {
                H1WireBytes(data) => pending = data[:]
                H1WireEof => return None
                H1WireAcknowledged | H1ProducerChunk(_) => ()
              }
            }
          }
          return h1_upload_finish_body(
            read, response_head, already, max_body_bytes,
          )
        } else {
          ignore(lanes.request_read())
        }
      H1WireEof => raise HttpForwardExchangeError::UnexpectedEof
    }
  }
}
