///|
priv struct H3Inbound {
  expected : Int64?
  limit : Int64
  wake_owner : @async.Cond
  changed : @async.Cond
  mut received : Int64
  mut demand : Int32?
  mut result : Result[Bytes?, Error]?
  mut failure : Error?
  mut data_ready : Bool
  mut finished : Bool
  mut eof : Bool
  mut stopping : Bool
  mut stopped : Bool
  mut closed : Bool
}

///|
fn H3Inbound::new(
  expected : Int64?,
  limit : Int64,
  wake_owner : @async.Cond,
) -> H3Inbound {
  {
    expected,
    limit,
    wake_owner,
    changed: @async.Cond(),
    received: 0L,
    demand: None,
    result: None,
    failure: None,
    data_ready: false,
    finished: false,
    eof: false,
    stopping: false,
    stopped: false,
    closed: false,
  }
}

///|
fn PendingRequest::admit_stream(
  self : PendingRequest,
  wake_owner : @async.Cond,
) -> Unit {
  guard self.route is Some((_, req, route)) && route.is_streaming() else {
    return
  }
  guard self.cap >= 0L else { return }
  let length = match req.inner().headers().get_all("content-length") {
    [] => None
    [raw] if !raw.is_empty() && raw.iter().all(ch => '0' <= ch && ch <= '9') => {
      let n = @string.parse_int64(raw) catch { _ => return }
      guard n <= self.cap else { return }
      Some(n)
    }
    _ => return
  }
  self.inbound = Some(H3Inbound::new(length, self.cap, wake_owner))
}

///|
fn H3Inbound::payload(self : H3Inbound) -> @web.Payload {
  @web.Payload::new(read=max_len => self.read(max_len))
}

///|
async fn H3Inbound::read(self : H3Inbound, max_len : Int32) -> Bytes? {
  guard max_len > 0 && self.demand is None else {
    raise @http.BodyError::BadLength("invalid HTTP/3 payload read")
  }
  if self.failure is Some(error) {
    raise error
  }
  if self.eof {
    return None
  }
  self.demand = Some(max_len)
  self.result = None
  self.wake_owner.broadcast()
  defer {
    self.demand = None
  }
  while !self.closed {
    match self.result {
      Some(Ok(data)) => return data
      Some(Err(error)) => raise error
      None => self.changed.wait()
    }
  }
  raise @http.BodyError::BadLength("HTTP/3 upload closed before completion")
}

///|
fn H3Inbound::close(self : H3Inbound) -> Unit {
  self.closed = true
  self.changed.broadcast()
}

///|
async fn H3Inbound::finish_handler(self : H3Inbound) -> Unit {
  if self.finished {
    return
  }
  self.stopping = true
  self.wake_owner.broadcast()
  while !self.closed && !self.stopped {
    self.changed.wait()
  }
  guard !self.closed else {
    raise @http.BodyError::BadLength("HTTP/3 upload closed before cleanup")
  }
}

///|
fn H3Connection::advance_reads(self : H3Connection, scratch : Bytes) -> Unit {
  guard !self.conn.is_closed() else { return }
  for id, pending in self.pending {
    guard pending.inbound is Some(input) && !input.closed else { continue }
    if input.stopping && !input.stopped {
      if !input.finished {
        self.conn.stop_request_body(id) catch {
          _ => {
            input.close()
            continue
          }
        }
      }
      input.stopped = true
      input.changed.broadcast()
      self.flush()
      continue
    }
    guard !input.stopping &&
      input.demand is Some(max_len) &&
      input.result is None else {
      continue
    }
    if input.data_ready {
      let cap_left = input.limit - input.received
      let declared_left = input.expected.map(length => length - input.received)
      let left = cap_left.min(declared_left.unwrap_or(cap_left))
      let want = if left == 0L {
        1
      } else {
        max_len.min(scratch.length()).to_int64().min(left).to_int()
      }
      // The provider can make a new event ready as a read completes.
      self.read_repoll = true
      let part = self.conn.read_body_bounded(id, scratch, max_len=want) catch {
        err => {
          input.fail(err)
          continue
        }
      }
      if part is Some(bytes) {
        let n = bytes.length().to_int64()
        if n > cap_left {
          input.fail(
            @http.BodyError::TooLarge(
              limit=input.limit,
              got=if input.received > @int64.MAX_VALUE - n {
                @int64.MAX_VALUE
              } else {
                input.received + n
              },
            ),
          )
        } else if declared_left is Some(left) && n > left {
          input.fail(
            @http.BodyError::BadLength("HTTP/3 body exceeds declared length"),
          )
        } else {
          input.received += n
          input.result = Some(Ok(Some(bytes)))
        }
        input.changed.broadcast()
        self.flush()
        continue
      }
      input.data_ready = false
    }
    if input.finished {
      if input.expected.unwrap_or(input.received) == input.received {
        input.eof = true
        input.result = Some(Ok(None))
      } else {
        input.fail(
          @http.BodyError::BadLength(
            "HTTP/3 body ended before its declared length",
          ),
        )
      }
      input.changed.broadcast()
    }
  }
}

///|
fn H3Inbound::fail(self : H3Inbound, error : Error) -> Unit {
  self.failure = Some(error)
  self.result = Some(Err(error))
  self.changed.broadcast()
}
