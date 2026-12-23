///|
/// A native TLS write awaiting completion. Only the exchange owner may step
/// the handle. WANT_READ and WANT_WRITE leave the exact arguments unchanged.
priv struct H1PendingTlsWrite {
  bytes : Bytes
  mut offset : Int32
}

///|
priv enum H1TlsWriteStep {
  H1WriteProgress
  H1WriteDone
  H1WriteNeedsRead
  H1WriteNeedsDrain
}

///|
fn H1PendingTlsWrite::step(
  self : H1PendingTlsWrite,
  handle : Int64,
) -> H1TlsWriteStep raise Http2GetOnceError {
  let left = self.bytes.length() - self.offset
  if left == 0 {
    return H1WriteDone
  }
  let n = verified_h2_write(handle, self.bytes, self.offset, left)
  match n {
    -1 => H1WriteNeedsRead
    -2 => H1WriteNeedsDrain
    n if n > 0 && n <= left => {
      self.offset += n
      if n == left {
        H1WriteDone
      } else {
        H1WriteProgress
      }
    }
    _ => raise Http2GetOnceError::IoFailed
  }
}

///|
priv enum H1RawEvent {
  H1WireBytes(Bytes)
  H1WireEof
  H1WireAcknowledged
  H1ProducerChunk(Bytes?)
}

///|
/// One outstanding read chunk and one outstanding write batch, including
/// batches still owned by the socket writer. Neither worker can access TLS.
priv struct H1RawLanes {
  outbound : @async.Queue[Bytes]
  events : @async.Queue[H1RawEvent]
  read_credit : @async.Queue[Unit]
  producer_credit : @async.Queue[Unit]
  mut outbound_pending : Bool
  mut read_pending : Bool
  mut read_ended : Bool
  mut producer_pending : Bool
  mut producer_ended : Bool
  mut final_received : Bool
}

///|
fn H1RawLanes::new() -> H1RawLanes {
  {
    outbound: @async.Queue(kind=Blocking(1)),
    events: @async.Queue(kind=Blocking(3)),
    read_credit: @async.Queue(kind=Blocking(1)),
    producer_credit: @async.Queue(kind=Blocking(1)),
    outbound_pending: false,
    read_pending: false,
    read_ended: false,
    producer_pending: false,
    producer_ended: false,
    final_received: false,
  }
}

///|
/// Single owner only. Does not wait for the socket or queue.
fn H1RawLanes::offer(self : H1RawLanes, bytes : Bytes) -> Bool raise {
  if self.outbound_pending || bytes.is_empty() || bytes.length() > 16384 {
    return false
  }
  if !self.outbound.try_put(bytes) {
    return false
  }
  self.outbound_pending = true
  true
}

///|
/// Only grant another read once the previous wire bytes were consumed by the owner.
fn H1RawLanes::request_read(self : H1RawLanes) -> Bool raise {
  if self.read_pending || self.read_ended || !self.read_credit.try_put(()) {
    return false
  }
  self.read_pending = true
  true
}

///|
/// Grant a single pull only after the previous chunk has been accepted by
/// the exchange owner, and never after a final response head has arrived.
fn H1RawLanes::request_chunk(self : H1RawLanes) -> Bool raise {
  if self.final_received ||
    self.producer_pending ||
    self.producer_ended ||
    !self.producer_credit.try_put(()) {
    return false
  }
  self.producer_pending = true
  true
}

///|
async fn H1RawLanes::producer_loop(
  self : H1RawLanes,
  next_chunk : async () -> Bytes?,
) -> Unit {
  for ;; {
    self.producer_credit.get()
    if self.final_received {
      return
    }
    let chunk = next_chunk()
    if chunk is Some(bytes) {
      guard !bytes.is_empty() && bytes.length() <= 16384 else {
        raise Http2GetOnceError::IoFailed
      }
    }
    self.events.put(H1ProducerChunk(chunk))
    if chunk is None {
      return
    }
  }
}

///|
/// The TLS owner alone receives events and releases a corresponding slot.
async fn H1RawLanes::next(self : H1RawLanes) -> H1RawEvent {
  let event = self.events.get()
  match event {
    H1WireBytes(_) => self.read_pending = false
    H1WireEof => {
      self.read_pending = false
      self.read_ended = true
    }
    H1WireAcknowledged => self.outbound_pending = false
    H1ProducerChunk(chunk) => {
      self.producer_pending = false
      self.producer_ended = chunk is None
    }
  }
  event
}

///|
async fn H1RawLanes::write_loop(
  self : H1RawLanes,
  raw : @server.TcpTransport,
) -> Unit {
  for ;; {
    let bytes = self.outbound.get()
    @server.Transport::write_all(raw, bytes[:])
    self.events.put(H1WireAcknowledged)
  }
}

///|
async fn H1RawLanes::read_loop(
  self : H1RawLanes,
  read_wire : async (Int32) -> Bytes?,
) -> Unit {
  for ;; {
    self.read_credit.get()
    // The lease reader first consumes CONNECT/handshake read-ahead.
    match read_wire(16384) {
      Some(bytes) => self.events.put(H1WireBytes(bytes))
      None => {
        self.events.put(H1WireEof)
        return
      }
    }
  }
}

///|
/// Scope a pair of native socket workers to one exchange owner. Task-group
/// return joins both workers; the caller remains responsible for the socket
/// and must not close it or release TLS inside drive.
async fn[T] with_h1_raw_lanes(
  raw : @server.TcpTransport,
  read_wire : async (Int32) -> Bytes?,
  next_chunk : async () -> Bytes?,
  drive : async (H1RawLanes, () -> Unit) -> T,
) -> T {
  with_h1_raw_lanes_and_producer(raw, read_wire, next_chunk, (lanes, producer) => {
    drive(lanes, () => producer.cancel())
  })
}

///|
async fn[T] with_h1_raw_lanes_and_producer(
  raw : @server.TcpTransport,
  read_wire : async (Int32) -> Bytes?,
  next_chunk : async () -> Bytes?,
  drive : async (H1RawLanes, @async.Task[Unit]) -> T,
) -> T {
  let lanes = H1RawLanes::new()
  let mut result = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => lanes.read_loop(read_wire))
    group.spawn_bg(no_wait=true, () => lanes.write_loop(raw))
    let producer = group.spawn(no_wait=true, () => {
      lanes.producer_loop(next_chunk)
    })
    result = Some(drive(lanes, producer))
  })
  guard result is Some(value) else { raise Http2GetOnceError::IoFailed }
  value
}

///|
/// Incremental head parsing within the TLS owner. On a final head it blocks
/// further producer pulls and returns any plaintext already past the head.
priv struct H1PumpResponseHead {
  mut pending : Bytes
  mut interim : UInt32
}

///|
fn H1PumpResponseHead::new() -> H1PumpResponseHead {
  { pending: b"", interim: 0U, }
}

///|
fn H1PumpResponseHead::feed(
  self : H1PumpResponseHead,
  lanes : H1RawLanes,
  plaintext : BytesView,
) -> (@http.ResponseHead, Bytes)? raise HttpForwardExchangeError {
  let input = @buffer.from_bytes(self.pending[:])
  input.write_bytesview(plaintext)
  let prefix = input.to_bytes()
  let mut offset = 0
  for ;; {
    let decoded = @http.parse_response_head(prefix[offset:]) catch {
      err => raise Decode(DecodeHead(err))
    }
    match decoded {
      Incomplete => {
        self.pending = prefix[offset:].to_owned()
        return None
      }
      Complete(head, used) => {
        offset += used
        if head.status >= 100 && head.status < 200 && head.status != 101 {
          guard self.interim < default_forward_informational_heads else {
            raise Decode(
              InformationalLimit(default_forward_informational_heads),
            )
          }
          self.interim += 1U
        } else {
          lanes.final_received = true
          self.pending = b""
          return Some((head, prefix[offset:].to_owned()))
        }
      }
    }
  }
}
