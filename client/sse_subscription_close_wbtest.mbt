///|
fn plain_eof_subscription_response() -> Bytes {
  b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\nid: next\ndata: ready\n\nid: incomplete\n"
}

///|
async test "bounded plain subscription accepts orderly close-delimited SSE EOF" {
  with_sse_loopback(plain_eof_subscription_response(), async fn(
    port,
    _request,
  ) {
    let client = Client::new()
    defer client.close()
    let events = []
    let result = client.subscribe_sse(
      "http://127.0.0.1:\{port}/feed",
      max_bytes=256,
      max_responses=1,
      total_timeout_ms=2000,
      last_event_id="saved",
      on_event=event => {
        events.push((event.id, event.data))
        true
      },
    )
    assert_eq(result.responses, 1)
    assert_eq(result.cursor, Some("next"))
    assert_eq(result.reason, ResponseLimit)
    assert_eq(events, [("next", "ready")])
  })
}

///|
async test "plain close-delimited subscription keeps byte and body limits" {
  with_sse_loopback(plain_eof_subscription_response(), async fn(
    port,
    _request,
  ) {
    let client = Client::new()
    defer client.close()
    let result = client.subscribe_sse(
      "http://127.0.0.1:\{port}/feed",
      max_bytes=3,
      max_responses=2,
      total_timeout_ms=2000,
      last_event_id="saved",
      on_event=_ => fail("partial event must not dispatch"),
    )
    assert_eq(result.responses, 1)
    assert_eq(result.cursor, Some("saved"))
    assert_eq(result.reason, ByteLimit)
  })
  with_sse_loopback(plain_eof_subscription_response(), async fn(
    port,
    _request,
  ) {
    let client = Client::new().max_body_bytes(4L)
    defer client.close()
    let failed = try {
      ignore(
        client.subscribe_sse(
          "http://127.0.0.1:\{port}/feed",
          max_bytes=256,
          max_responses=1,
          total_timeout_ms=2000,
          on_event=_ => fail("oversized event must not dispatch"),
        ),
      )
      false
    } catch {
      ClientError::BodyTooLarge(4L) => true
      err => raise err
    }
    assert_true(failed)
  })
}

///|
async test "plaintext EOF framing does not relax one-shot or confirmed batch boundaries" {
  for mode in [0, 1, 2] {
    with_sse_loopback(plain_eof_subscription_response(), async fn(
      port,
      _request,
    ) {
      let client = Client::new()
      defer client.close()
      let url = "http://127.0.0.1:\{port}/feed"
      let refused = try {
        match mode {
          0 =>
            ignore(
              client.consume_sse_once(url, max_bytes=256, on_event=_ => true),
            )
          1 =>
            ignore(client.consume_sse(url, max_bytes=256, on_event=_ => true))
          _ =>
            ignore(
              client.consume_sse_batches(
                url,
                max_bytes=256,
                max_responses=1,
                total_timeout_ms=2000,
                on_event=_ => true,
                confirm_checkpoint=_ => ConfirmAndStop,
              ),
            )
        }
        false
      } catch {
        ClientError::Io(message) =>
          message == "expected chunked or fixed-length SSE framing"
        err => raise err
      }
      assert_true(refused)
    })
  }
}

///|
async test "plain subscription does not treat unsupported transfer coding as EOF framing" {
  let response = b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: gzip\r\nConnection: close\r\n\r\ndata: bytes\n\n"
  with_sse_loopback(response, async fn(port, _request) {
    let client = Client::new()
    defer client.close()
    let refused = try {
      ignore(
        client.subscribe_sse(
          "http://127.0.0.1:\{port}/feed",
          max_bytes=256,
          max_responses=1,
          total_timeout_ms=2000,
          on_event=_ => fail("transfer coding must not dispatch"),
        ),
      )
      false
    } catch {
      ClientError::Io(message) =>
        message == "expected chunked or fixed-length SSE framing"
      err => raise err
    }
    assert_true(refused)
  })
}

///|
async test "plain EOF-delimited subscription stops before the peer closes" {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  let released : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        let peer = server.accept()
        defer peer.close()
        ignore(peer.read_until(b"\r\n\r\n", include_delimiter=true))
        peer.write(plain_eof_subscription_response())
        // Neither send EOF nor close until the client has consumed its event.
        assert_true(peer.read() is None)
        released.put(())
      })
      let client = Client::new()
      defer client.close()
      let seen = []
      let result = client.subscribe_sse(
        "http://127.0.0.1:\{port}/feed",
        max_bytes=256,
        max_responses=2,
        total_timeout_ms=2000,
        last_event_id="saved",
        on_event=event => {
          seen.push(event.data)
          false
        },
      )
      assert_eq(result.responses, 1)
      assert_eq(result.reason, ConsumerStopped)
      assert_eq(result.cursor, Some("saved"))
      assert_eq(seen, ["ready"])
      released.get()
    })
  })
}
