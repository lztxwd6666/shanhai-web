///|
/// Snapshot made by the sole TLS owner after the complete response.
/// A future pool handoff must also join all workers and check the lease.
priv struct H1UploadCompletion {
  response : HttpForwardExchangeResult
  request_fully_acked : Bool
  raw_lanes_idle : Bool
}

///|
async fn h1_pump_drive(
  handle : Int64,
  lanes : H1RawLanes,
  head_wire : Bytes,
  content_length : Int64?,
  max_body_bytes : Int32,
  stop_producer : () -> Unit,
) -> H1UploadCompletion {
  let (response, request_fully_acked, raw_lanes_idle) = h1_pump_with_final(
    handle,
    lanes,
    head_wire,
    content_length,
    stop_producer,
    (head, already) => {
      h1_pump_finish_body(handle, lanes, head, already, max_body_bytes)
    },
  )
  { response, request_fully_acked, raw_lanes_idle, }
}

///|
/// Keep the single TLS owner through the final-head transition.
async fn[T] h1_pump_with_final(
  handle : Int64,
  lanes : H1RawLanes,
  head_wire : Bytes,
  content_length : Int64?,
  stop_producer : () -> Unit,
  finish : async (@http.ResponseHead, Bytes) -> T,
) -> (T, Bool, Bool) {
  let parser = H1PumpResponseHead::new()
  let mut remaining = content_length
  let mut terminal_queued = false
  let mut pending : H1PendingTlsWrite? = Some({ bytes: head_wire, offset: 0, })
  let mut write_needs_input = false
  let mut write_retry = false
  let mut read_ready = true
  let mut read_needs_drain = false
  let read_buf = Bytes::make(16384, b'\x00')
  for ;; {
    h1_pump_offer_output(handle, lanes)

    let drained = verified_h2_pending(handle) == 0 && !lanes.outbound_pending
    // After WANT_READ on SSL_write, do not call SSL_read in place of the
    // pending write. Only feed ciphertext and retry the original arguments.
    if !write_retry && read_ready && (!read_needs_drain || drained) {
      let n = verified_h2_read(handle, read_buf, read_buf.length())
      match n {
        -1 => {
          read_ready = false
          read_needs_drain = false
          if verified_h2_pending(handle) > 0 && !lanes.outbound_pending {
            continue
          }
        }
        -2 => {
          read_needs_drain = true
          guard verified_h2_pending(handle) > 0 || lanes.outbound_pending else {
            raise Http2GetOnceError::IoFailed
          }
          continue
        }
        n if n > 0 => {
          read_needs_drain = false
          if parser.feed(lanes, read_buf[:n]) is Some((head, already)) {
            stop_producer()
            // No TLS write retry can be pending here. Discard any unsent
            // plaintext and never ask the producer for another chunk.
            let response = finish(head, already)
            return (
              response,
              (remaining == Some(0L) || terminal_queued) &&
              pending is None &&
              !lanes.outbound_pending &&
              verified_h2_pending(handle) == 0,
              !lanes.read_pending &&
              !lanes.read_ended &&
              !lanes.outbound_pending,
            )
          }
          continue
        }
        _ => raise Http2GetOnceError::IoFailed
      }
    }

    if !read_needs_drain && !write_needs_input && drained && pending is Some(op) {
      match op.step(handle) {
        H1WriteDone => {
          pending = None
          write_retry = false
        }
        H1WriteProgress => write_retry = false
        H1WriteNeedsRead => {
          write_needs_input = true
          write_retry = true
        }
        H1WriteNeedsDrain => {
          write_retry = true
          guard verified_h2_pending(handle) > 0 else {
            raise Http2GetOnceError::IoFailed
          }
        }
      }
      continue
    }
    if pending is None && drained && remaining != Some(0L) && !terminal_queued {
      ignore(lanes.request_chunk())
    }
    if !read_ready || write_needs_input {
      ignore(lanes.request_read())
    }

    match lanes.next() {
      H1WireBytes(bytes) => {
        guard !bytes.is_empty() &&
          verified_h2_feed(handle, bytes, 0, bytes.length()) == bytes.length() else {
          raise Http2GetOnceError::IoFailed
        }
        read_ready = true
        write_needs_input = false
      }
      H1WireEof => raise Http2GetOnceError::IoFailed
      H1WireAcknowledged => ()
      H1ProducerChunk(chunk) => {
        guard pending is None else { raise Http2GetOnceError::IoFailed }
        match chunk {
          Some(bytes) => {
            let wire = match remaining {
              Some(left) => {
                guard bytes.length().to_int64() <= left else {
                  raise Http2GetOnceError::IoFailed
                }
                remaining = Some(left - bytes.length().to_int64())
                bytes
              }
              None => {
                let encoded = @buffer.Buffer()
                @http.encode_chunk(encoded, bytes[:])
                encoded.to_bytes()
              }
            }
            pending = Some({ bytes: wire, offset: 0, })
          }
          None => {
            guard remaining is None && !terminal_queued else {
              raise Http2GetOnceError::IoFailed
            }
            let encoded = @buffer.Buffer()
            @http.encode_last_chunk(encoded)
            terminal_queued = true
            pending = Some({ bytes: encoded.to_bytes(), offset: 0, })
          }
        }
      }
    }
  }
}

///|
fn h1_pump_offer_output(handle : Int64, lanes : H1RawLanes) -> Unit raise {
  let output = verified_h2_pending(handle)
  if !lanes.outbound_pending && output > 0 {
    let bytes = Bytes::make(output.min(16384), b'\x00')
    let used = verified_h2_drain(handle, bytes, bytes.length())
    guard used > 0 &&
      used <= bytes.length() &&
      lanes.offer(bytes[:used].to_owned()) else {
      raise Http2GetOnceError::IoFailed
    }
  }
}

///|
/// Continue the same owner's TLS read side after the final head. There is
/// no upload operation to resume, and an already granted producer result
/// is discarded. Raw workers remain joined to the outer exchange scope.
async fn h1_pump_response_read(
  handle : Int64,
  lanes : H1RawLanes,
  limit : Int32,
  require_close_notify~ : Bool = false,
) -> Bytes? {
  let bytes = Bytes::make(limit.min(16384), b'\x00')
  let mut need_input = false
  let mut need_flush = false
  for ;; {
    h1_pump_offer_output(handle, lanes)
    if !need_input &&
      (
        !need_flush ||
        (verified_h2_pending(handle) == 0 && !lanes.outbound_pending)
      ) {
      let n = verified_h2_read(handle, bytes, bytes.length())
      match n {
        n if n > 0 => return Some(bytes[:n].to_owned())
        -3 => return None
        -1 => {
          need_input = true
          need_flush = false
          if verified_h2_pending(handle) > 0 && !lanes.outbound_pending {
            continue
          }
        }
        -2 => {
          need_flush = true
          guard verified_h2_pending(handle) > 0 || lanes.outbound_pending else {
            raise Http2GetOnceError::IoFailed
          }
          continue
        }
        _ => raise Http2GetOnceError::IoFailed
      }
    }
    if need_input {
      ignore(lanes.request_read())
    }
    match lanes.next() {
      H1WireBytes(chunk) => {
        guard !chunk.is_empty() &&
          verified_h2_feed(handle, chunk, 0, chunk.length()) == chunk.length() else {
          raise Http2GetOnceError::IoFailed
        }
        need_input = false
      }
      H1WireEof => {
        // The verified close-delimited streaming path may complete only on
        // SSL_read's authenticated close-notify (-3 above), never TCP EOF.
        guard !require_close_notify else { raise Http2GetOnceError::IoFailed }
        return None
      }
      H1WireAcknowledged | H1ProducerChunk(_) => ()
    }
  }
}

///|
async fn h1_pump_finish_body(
  handle : Int64,
  lanes : H1RawLanes,
  head : @http.ResponseHead,
  already : Bytes,
  max_body_bytes : Int32,
) -> HttpForwardExchangeResult {
  let read = limit => h1_pump_response_read(handle, lanes, limit)
  h1_upload_finish_body(read, head, already, max_body_bytes)
}

///|
async fn h1_upload_finish_body(
  read : async (Int32) -> Bytes?,
  head : @http.ResponseHead,
  already : Bytes,
  max_body_bytes : Int32,
) -> HttpForwardExchangeResult {
  let plan = plan_http_forward_response(
    Get,
    head,
    max_body_bytes=max_body_bytes.to_int64(),
  ) catch {
    HttpForwardResponseError::UnsupportedFraming(@http.Chunked) => {
      let (body, unread) = receive_forward_chunked_body(
        read,
        already[:],
        max_body_bytes,
        reset_content=head.status == 205,
      )
      return { head, body, unread, }
    }
    HttpForwardResponseError::UnsupportedFraming(@http.CloseDelimited) if head.status !=
      205 &&
      !head.headers.contains("transfer-encoding") => {
      let body = receive_forward_eof_body(read, already[:], max_body_bytes)
      return { head, body, unread: b"", }
    }
    err => raise err
  }
  match plan {
    NoBody => { head, body: b"", unread: already, }
    FixedLength(length) => {
      let (body, unread) = receive_forward_body(
        read,
        already[:],
        length.to_int(),
      )
      { head, body, unread, }
    }
    AwaitFinal => raise Http2GetOnceError::IoFailed
  }
}
