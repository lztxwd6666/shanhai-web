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
  content_length : Int64?,
  max_body_bytes : Int32,
  stop_producer : () -> Unit,
) -> HttpForwardExchangeResult {
  h1_plain_upload_with_final(lanes, head, content_length, stop_producer, (
    read,
    response_head,
    already,
  ) => h1_upload_finish_body(read, response_head, already, max_body_bytes))
}

///|
async fn[T] h1_plain_upload_with_final(
  lanes : H1RawLanes,
  head : Bytes,
  content_length : Int64?,
  stop_producer : () -> Unit,
  finish : async (async (Int32) -> Bytes?, @http.ResponseHead, Bytes) -> T,
) -> T {
  let parser = H1PumpResponseHead::new()
  let mut remaining = content_length
  let mut chunk_tail = b""
  let mut terminal_queued = false
  guard lanes.offer(head) else {
    raise ClientError::Io("cannot send upload head")
  }
  ignore(lanes.request_read())
  for ;; {
    match lanes.next() {
      H1WireAcknowledged =>
        if !chunk_tail.is_empty() {
          guard lanes.offer(chunk_tail) else {
            raise ClientError::Io("cannot send upload chunk tail")
          }
          chunk_tail = b""
        } else if remaining != Some(0L) && !terminal_queued {
          ignore(lanes.request_chunk())
        }
      H1ProducerChunk(chunk) =>
        match (remaining, chunk) {
          (Some(left), Some(bytes)) => {
            guard bytes.length().to_int64() <= left && lanes.offer(bytes) else {
              raise ClientError::Io("invalid streaming upload chunk")
            }
            remaining = Some(left - bytes.length().to_int64())
          }
          (None, _) => {
            let encoded = @buffer.Buffer()
            match chunk {
              Some(bytes) => @http.encode_chunk(encoded, bytes[:])
              None => {
                @http.encode_last_chunk(encoded)
                terminal_queued = true
              }
            }
            let wire = encoded.to_bytes()
            // Framing can take a maximum-size chunk past the raw lane cap.
            // Hold only the short tail and send it before granting another pull.
            let first = wire.length().min(16384)
            guard lanes.offer(wire[:first].to_owned()) else {
              raise ClientError::Io("cannot send upload chunk")
            }
            chunk_tail = wire[first:].to_owned()
          }
          (Some(_), None) =>
            raise ClientError::Io("invalid streaming upload chunk")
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
          return finish(read, response_head, already)
        } else {
          ignore(lanes.request_read())
        }
      H1WireEof => raise HttpForwardExchangeError::UnexpectedEof
    }
  }
}
