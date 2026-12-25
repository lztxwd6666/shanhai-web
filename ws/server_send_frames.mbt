///|
/// A complete application message goes under the existing write lock. A
/// concurrent message or control write cannot interleave bytes or introduce
/// a new data opcode between continuations. An already-started message can
/// finish before the closing handshake writes its first frame.
async fn Conn::try_write_message(self : Conn, message : Frame) -> SendOutcome {
  guard self.close_state is Open else { return Disconnected }
  try {
    self.write_lock.acquire()
    defer self.write_lock.release()
    // Closing may have begun while this message waited for the writer.
    guard self.close_state is Open else { return Disconnected }
    if message.payload.length() <= default_limits.max_payload {
      (self.write)(encode(message))
    } else {
      // A partial message cannot be followed by an unrelated data opcode.
      errdefer {
        self.close_state = Closed
      }
      self.write_message_fragments(message)
    }
    // A cancelled peer-echo owner can retire while this callback is already
    // in flight. No bytes already submitted can be recalled, but that
    // abnormal retirement cannot be reported as a successful message.
    if self.close_state is Closed {
      Disconnected
    } else {
      Sent
    }
  } catch {
    _ => Disconnected
  }
}

///|
/// Use the ordinary 64 KiB frame cap also used by owned clients. The configured
/// receive-side Limits and max_message do not change outbound message length.
async fn Conn::write_message_fragments(self : Conn, message : Frame) -> Unit {
  let mut offset = 0
  while offset < message.payload.length() && self.close_state != Closed {
    let take = (message.payload.length() - offset).min(
      default_limits.max_payload,
    )
    let end = offset + take
    let part : Frame = {
      ..message,
      opcode: if offset == 0 {
        message.opcode
      } else {
        Continuation
      },
      fin: end == message.payload.length(),
      rsv1: offset == 0 && message.rsv1,
      payload: message.payload[offset:end].to_owned(),
    }
    (self.write)(encode(part))
    offset = end
    if offset < message.payload.length() && self.close_state != Closed {
      @async.pause()
    }
  }
}

///|
/// A local close claims the protocol state only after acquiring the writer.
/// A cancelled waiter therefore has no state or wire effect. If a peer
/// Close arrives first it claims Closing and owns its reply; the unsent
/// local request then becomes a no-op. An in-flight local Close whose write
/// fails or is cancelled retires the transport before releasing the writer.
async fn Conn::start_local_close(self : Conn, payload : Bytes) -> Unit {
  guard self.close_state is Open else { return }
  try {
    self.write_lock.acquire()
    defer self.write_lock.release()
    guard self.close_state is Open else { return }
    self.close_state = Closing
    errdefer {
      self.close_state = Closed
    }
    let frame : Frame = {
      fin: true,
      rsv1: false,
      rsv2: false,
      rsv3: false,
      opcode: Close,
      payload,
    }
    (self.write)(encode(frame))
  } catch {
    _ => if @async.is_being_cancelled() { @async.pause() }
  }
}

///|
/// Finish a valid peer Close without suppressing an already-owed local Close.
/// A normal handshake publishes Closed only after the writer has finished its
/// Close; a failed fragmented write publishes Closed while still holding the
/// writer. Cancelling the queued peer echo also retires; a writer with an
/// already-started callback then stops before the next frame.
async fn Conn::finish_peer_close(self : Conn, payload : Bytes) -> Unit {
  // Once the valid peer Close is observed, its receiver owns completing the
  // handshake. Cancellation of either the queued echo or the barrier behind
  // a local Close abandons it: publish abnormal retirement immediately,
  // without shielding an unbounded writer wait. An already-started callback
  // may finish, but no next frame or successful data message may follow.
  errdefer {
    self.close_state = Closed
  }
  match self.close_state {
    Open => {
      // RFC 6455 §5.5.1: the peer initiated close; echo once. A local
      // request still waiting for the writer has not sent a Close and must
      // yield to this peer reply.
      self.close_state = Closing
      let reply : Frame = {
        fin: true,
        rsv1: false,
        rsv2: false,
        rsv3: false,
        opcode: Close,
        payload,
      }
      // Normal completion publishes Closed under the writer lock.
      // Cancellation before acquisition instead retires via errdefer;
      // the receiver's cancellation propagates, not a normal Close result.
      self.write_frame_quiet(reply, finish_close=true)
    }
    Closing => {
      // A local Close claims Closing only while holding the writer. This
      // barrier waits for an actual in-flight Close, not an unsent waiter.
      // A failed/cancelled close write already retired the transport while
      // holding the writer; a successful local Close needs no second reply.
      self.write_lock.acquire()
      defer self.write_lock.release()
      self.close_state = Closed
    }
    Closed => ()
  }
}
