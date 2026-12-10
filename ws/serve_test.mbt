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
