///|
priv enum H3Write {
  Head(Array[(String, String)], Bool)
  Body(BytesView, Bool)
  Trailers(Array[(String, String)])
  Abandon
}

///|
/// One command and reply per response worker. This handle owns no QUIC
/// objects; the UDP loop advances it without awaiting the worker.
priv struct H3Outbound {
  wake_owner : @async.Cond
  ready : @async.Cond
  supports_trailers : Bool
  mut command : H3Write?
  mut reply : Result[Int32, Error]?
  mut blocked : Bool
  mut closed : Bool
}

///|
fn H3Outbound::new(
  wake_owner : @async.Cond,
  supports_trailers : Bool,
) -> H3Outbound {
  {
    wake_owner,
    ready: @async.Cond::Cond(),
    supports_trailers,
    command: None,
    reply: None,
    blocked: false,
    closed: false,
  }
}

///|
fn H3Outbound::close(self : H3Outbound) -> Unit {
  self.closed = true
  self.command = None
  self.ready.broadcast()
}

///|
async fn H3Outbound::submit(self : H3Outbound, command : H3Write) -> Int32 {
  guard !self.closed && self.command is None else {
    raise Failure("HTTP/3 response mailbox is not available")
  }
  self.command = Some(command)
  self.reply = None
  self.blocked = false
  self.wake_owner.broadcast()
  defer {
    self.command = None
  }
  while !self.closed {
    match self.reply {
      Some(Ok(n)) => return n
      Some(Err(err)) => raise err
      None => self.ready.wait()
    }
  }
  raise Failure("HTTP/3 response stream closed")
}

///|
fn H3Connection::advance_writes(self : H3Connection, retry~ : Bool) -> Unit {
  guard !self.conn.is_closed() else { return }
  let mut wrote = self.advance_continue(retry)
  for stream, out in self.outbound {
    guard !out.closed &&
      out.reply is None &&
      (retry || !out.blocked) &&
      out.command is Some(command) &&
      (
        command is Abandon ||
        !(self.continues.get(stream) is Some(ContinueQueued | ContinueBlocked))
      ) else {
      continue
    }
    let n = self.attempt_write(stream, command) catch {
      err => {
        out.reply = Some(Err(err))
        out.ready.broadcast()
        continue
      }
    }
    match n {
      Some(n) => {
        out.reply = Some(Ok(n))
        out.ready.broadcast()
        wrote = true
      }
      None => out.blocked = true
    }
  }
  if wrote {
    self.flush()
  }
}

///|
fn H3Connection::attempt_write(
  self : H3Connection,
  stream : Int64,
  command : H3Write,
) -> Int32? raise @quic.QuicError {
  match command {
    Head(headers, fin) => {
      let sent = if self.continues.get(stream) is Some(ContinueSent) {
        self.conn.try_send_final_response(stream, headers, fin~)
      } else {
        self.conn.try_send_response(stream, headers, fin~)
      }
      if sent {
        Some(0)
      } else {
        None
      }
    }
    Body(data, fin) =>
      match self.conn.try_send_body(stream, data, fin~) {
        Some(0) if data.length() > 0 => None
        count => count
      }
    Trailers(fields) =>
      if self.conn.try_send_trailers(stream, fields) {
        Some(0)
      } else {
        None
      }
    Abandon => {
      self.conn.cancel_response(stream)
      Some(0)
    }
  }
}
