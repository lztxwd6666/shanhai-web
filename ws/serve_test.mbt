///|
/// A minimal upgrade request: `accept` computes the handshake from the key it
/// is given, so only the subprotocol lookup touches the request.
fn ws_unit_request() -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/chat",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
/// Poll until `cond` holds, yielding to the takeover task in between.
async fn ws_wait_until(cond : () -> Bool, timeout_ms : Int32) -> Bool {
  let mut waited = 0
  while waited < timeout_ms {
    if cond() {
      return true
    }
    @async.sleep(5)
    waited = waited + 5
  }
  cond()
}

///|
/// Decode the first frame a takeover wrote and return its close code.
///
/// The unit path writes only WebSocket frames (the driver writes the HTTP head),
/// so the first frame is the Close frame under test.
fn ws_close_code(bytes : Bytes) -> Int32 raise {
  let decoded = decode(bytes, is_client=false) catch {
    _ => fail("not a websocket frame")
  }
  match decoded {
    Decoded::Frame(frame, _used) => {
      assert_eq(frame.opcode, Opcode::Close)
      assert_eq(frame.payload.length(), 2)
      (frame.payload[0].to_int() << 8) | frame.payload[1].to_int()
    }
    Decoded::NeedMore => fail("incomplete close frame")
  }
}

///|
/// A cancelled WebSocket sends Close 1001 (going away), the code a server uses
/// when it is shutting down.
async test "a cancelled websocket sends Close 1001" {
  let started = @ref.Ref(false)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", async fn(
    _conn,
  ) {
    started.val = true
    @async.sleep(1_000)
  })
  let handler = match response.take_upgrade() {
    Some(handler) => handler
    None => fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let read : async () -> Bytes? = fn() { None }
  @async.with_timeout(5_000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => handler(sink, read))
      assert_true(
        ws_wait_until(fn() { started.val }, 2_000),
        msg="on_open never ran",
      )
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  }) catch {
    _ => fail("takeover did not return after cancellation")
  }
  assert_eq(ws_close_code(sink.bytes()), 1001)
}

///|
/// The normal path still sends Close 1000: the shutdown close code must not
/// leak into an ordinary handler return.
async test "a normally finished websocket still sends Close 1000" {
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", fn(
    _conn,
  ) {
    ()
  })
  let handler = match response.take_upgrade() {
    Some(handler) => handler
    None => fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let read : async () -> Bytes? = fn() { None }
  @async.with_timeout(5_000, async fn() { handler(sink, read) }) catch {
    _ => fail("takeover did not finish")
  }
  assert_eq(ws_close_code(sink.bytes()), 1000)
}

///|
async test "normal handler return reads the peer Close reply instead of abandoning it" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let reads = @ref.Ref(0)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", conn => {
    captured.val = Some(conn)
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let reply = encode(
    {
      fin: true,
      rsv1: false,
      rsv2: false,
      rsv3: false,
      opcode: Close,
      payload: b"\x03\xe8",
    },
    mask=b"\x01\x02\x03\x04",
  )
  let read : async () -> Bytes? = () => {
    reads.val = reads.val + 1
    assert_eq(ws_close_code(sink.bytes()), 1000)
    if reads.val == 1 {
      Some(reply)
    } else {
      None
    }
  }
  @async.with_timeout(3000, () => handler(sink, read))
  assert_eq(reads.val, 1)
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
  assert_eq(sink.bytes(), b"\x88\x02\x03\xe8")
}

///|
async test "normal handler final Close gives a quiet peer only a bounded reply wait" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let read_started = @ref.Ref(false)
  let quiet : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", conn => {
    captured.val = Some(conn)
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let read : async () -> Bytes? = async fn() {
    read_started.val = true
    quiet.get()
  }
  let started = @async.now()
  @async.with_timeout(3000, () => handler(sink, read))
  let elapsed = @async.now() - started
  assert_true(read_started.val)
  assert_true(elapsed >= 500L && elapsed < 2500L)
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
  assert_eq(sink.bytes(), b"\x88\x02\x03\xe8")
}

///|
fn finalizer_test_frame(opcode : Opcode, payload : Bytes) -> Bytes {
  encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask=b"\x0a\x0b\x0c\x0d",
  )
}

///|
async test "a returning handler that already sent Close consumes trailing data Ping and peer reply once" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", async fn(
    conn,
  ) {
    captured.val = Some(conn)
    conn.close()
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let incoming = [
    finalizer_test_frame(Text, b"last in-flight update"),
    finalizer_test_frame(Ping, b"ok"),
    finalizer_test_frame(Close, b"\x03\xe8"),
  ]
  let reads = @ref.Ref(0)
  let read : async () -> Bytes? = () => {
    if reads.val < incoming.length() {
      let next = incoming[reads.val]
      reads.val = reads.val + 1
      Some(next)
    } else {
      None
    }
  }
  @async.with_timeout(3000, () => handler(sink, read))
  assert_eq(reads.val, 3)
  assert_eq(sink.bytes(), b"\x88\x02\x03\xe8\x8a\x02ok")
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
  assert_true(conn.write_lock.try_acquire())
  conn.write_lock.release()
}

///|
async test "shutdown while normal finalizer waits does not send a second Close 1001" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let reading : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let quiet : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", conn => {
    captured.val = Some(conn)
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let read : async () -> Bytes? = async fn() {
    reading.put(())
    quiet.get()
  }
  @async.with_timeout(2500, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => handler(sink, read))
      reading.get()
      assert_eq(sink.bytes(), b"\x88\x02\x03\xe8")
      task.cancel()
      task.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
    })
  })
  assert_eq(sink.bytes(), b"\x88\x02\x03\xe8")
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
}

///|
struct StalledFinalizerSink {
  attempted : Array[Bytes]
  started : @async.Queue[Unit]
  quiet : @async.Queue[Unit]
}

///|
fn StalledFinalizerSink::new() -> StalledFinalizerSink {
  {
    attempted: [],
    started: @async.Queue(kind=Unbounded),
    quiet: @async.Queue(kind=Unbounded),
  }
}

///|
impl @web.BodySink for StalledFinalizerSink with fn write(self, data) {
  self.attempted.push(data)
  self.started.put(())
  self.quiet.get()
}

///|
impl @web.BodySink for StalledFinalizerSink with fn end(_self) {

}

///|
async test "normal close grace also bounds a stalled Close write" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", conn => {
    captured.val = Some(conn)
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = StalledFinalizerSink::new()
  let read : async () -> Bytes? = () => {
    fail("must not read after a stalled write")
  }
  let started = @async.now()
  @async.with_timeout(3000, () => handler(sink, read))
  let elapsed = @async.now() - started
  assert_true(elapsed >= 500L && elapsed < 2500L)
  assert_eq(sink.attempted, [b"\x88\x02\x03\xe8"])
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
  assert_true(conn.write_lock.try_acquire())
  conn.write_lock.release()
}

///|
async test "cancelled handler attempts Close 1001 once and bounds a stalled shutdown write" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let running : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let quiet : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", async fn(
    conn,
  ) {
    captured.val = Some(conn)
    running.put(())
    quiet.get()
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = StalledFinalizerSink::new()
  let read : async () -> Bytes? = () => {
    fail("cancelled handler must not read a reply")
  }
  @async.with_timeout(3500, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => handler(sink, read))
      running.get()
      let started = @async.now()
      task.cancel()
      sink.started.get()
      task.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        err => raise err
      }
      let elapsed = @async.now() - started
      assert_true(elapsed >= 500L && elapsed < 2500L)
    })
  })
  assert_eq(sink.attempted, [b"\x88\x02\x03\xe9"])
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(conn.state(), Closed)
  assert_true(conn.write_lock.try_acquire())
  conn.write_lock.release()
}

///|
async test "handler errors keep the bounded best-effort normal Close without a reply wait" {
  let captured : @ref.Ref[Conn?] = @ref.Ref(None)
  let response = accept(ws_unit_request(), "dGhlIHNhbXBsZSBub25jZQ==", conn => {
    captured.val = Some(conn)
    raise Failure("business error")
  })
  guard response.take_upgrade() is Some(handler) else {
    fail("accept returned no takeover")
  }
  let sink = @web.BufferSink::new()
  let reads = @ref.Ref(0)
  let read : async () -> Bytes? = () => {
    reads.val += 1
    None
  }
  @async.with_timeout(2000, () => handler(sink, read))
  guard captured.val is Some(conn) else { fail("expected connection") }
  assert_eq(reads.val, 0)
  assert_eq(sink.bytes(), b"\x88\x02\x03\xe8")
  assert_eq(conn.state(), Closed)
}
