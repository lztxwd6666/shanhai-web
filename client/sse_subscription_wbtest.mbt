///|
fn subscription_response() -> Bytes {
  let body = "id: next\ndata: ready\n\n"
  @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: " +
    body.length().to_string() +
    "\r\n\r\n" +
    body,
  )
}

///|
async test "bounded subscription validates policy and opaque resume IDs before dialing" {
  let client = Client::new()
  defer client.close()
  for
    (count, delay, deadline) in [
      (0, 1, 1000),
      (65, 1, 1000),
      (2, 0, 1000),
      (2, 1, 0),
    ] {
    let refused = try {
      ignore(
        client.subscribe_sse(
          "not a URL",
          max_bytes=32,
          max_responses=count,
          reconnect_delay_ms=delay,
          total_timeout_ms=deadline,
          on_event=_ => true,
        ),
      )
      false
    } catch {
      ClientError::Io(_) => true
      err => raise err
    }
    assert_true(refused)
  }
  let invalid_ceiling = try {
    ignore(
      client.subscribe_sse(
        "not a URL",
        max_bytes=32,
        max_responses=2,
        reconnect_delay_ms=50,
        max_reconnect_delay_ms=49,
        total_timeout_ms=1000,
        on_event=_ => true,
      ),
    )
    false
  } catch {
    ClientError::Io(_) => true
    err => raise err
  }
  assert_true(invalid_ceiling)
  assert_eq(subscription_cursor(Some("")), None)
  assert_eq(subscription_cursor(Some("書架-é")), Some("書架-é"))
  for value in ["not round-trippable ", "書".repeat(2800)] {
    let refused = try {
      ignore(subscription_cursor(Some(value)))
      false
    } catch {
      ClientError::Io(_) => true
      err => raise err
    }
    assert_true(refused)
  }
}

///|
async test "bounded subscription never waits after reaching its response cap" {
  with_sse_loopback(subscription_response(), async fn(port, _request) {
    let client = Client::new()
    defer client.close()
    let seen : Array[String] = []
    let result = client.subscribe_sse(
      "http://127.0.0.1:\{port}/feed",
      max_bytes=256,
      max_responses=1,
      total_timeout_ms=2000,
      reconnect_delay_ms=30000,
      on_event=event => {
        seen.push(event.data)
        true
      },
    )
    assert_eq(result.responses, 1)
    assert_eq(result.cursor, Some("next"))
    assert_eq(result.reason, ResponseLimit)
    assert_eq(seen, ["ready"])
  })
}

///|
async test "bounded subscription keeps prior cursor on callback stop or byte limit" {
  for budget in [256, 3] {
    with_sse_loopback(subscription_response(), async fn(port, _request) {
      let client = Client::new()
      defer client.close()
      let mut count = 0
      let result = client.subscribe_sse(
        "http://127.0.0.1:\{port}/feed",
        max_bytes=budget,
        max_responses=2,
        total_timeout_ms=2000,
        reconnect_delay_ms=30000,
        last_event_id="prior",
        on_event=_ => {
          count += 1
          false
        },
      )
      assert_eq(result.responses, 1)
      assert_eq(result.cursor, Some("prior"))
      assert_eq(
        result.reason,
        if budget == 3 {
          ByteLimit
        } else {
          ConsumerStopped
        },
      )
      assert_eq(count, if budget == 3 { 0 } else { 1 })
    })
  }
}

///|
async test "bounded subscription includes the reopen delay in its total deadline" {
  with_sse_loopback(subscription_response(), async fn(port, _request) {
    let client = Client::new()
    defer client.close()
    let mut count = 0
    let expired = try {
      ignore(
        client.subscribe_sse(
          "http://127.0.0.1:\{port}/feed",
          max_bytes=256,
          max_responses=2,
          total_timeout_ms=500,
          reconnect_delay_ms=30000,
          on_event=_ => {
            count += 1
            true
          },
        ),
      )
      false
    } catch {
      ClientError::Timeout => true
      err => raise err
    }
    assert_true(expired)
    assert_eq(count, 1)
  })
}

///|
async test "caller can cancel subscription after first complete response" {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  let released : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let mut events = 0
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        let peer = server.accept()
        defer peer.close()
        ignore(peer.read_until(b"\r\n\r\n", include_delimiter=true))
        peer.write(subscription_response())
        assert_true(peer.read() is None)
        released.put(())
      })
      let subscription = group.spawn(no_wait=true, async fn() {
        let client = Client::new()
        defer client.close()
        ignore(
          client.subscribe_sse(
            "http://127.0.0.1:\{port}/feed",
            max_bytes=256,
            max_responses=10,
            total_timeout_ms=60000,
            reconnect_delay_ms=30000,
            on_event=_ => {
              events += 1
              true
            },
          ),
        )
      })
      released.get()
      subscription.cancel()
      let cancelled = try {
        subscription.wait()
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
    })
  })
  assert_eq(events, 1)
}

///|
async test "zero retry hint does not wait for a large ceiling or change a completed cursor" {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  @async.with_timeout(4000, async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        let body = "id: next\n\nretry: 0\n"
        let responses = [
          @utf8.encode(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: " +
            body.length().to_string() +
            "\r\n\r\n" +
            body,
          ),
          b"HTTP/1.1 204 No Content\r\n\r\n",
        ]
        for response in responses {
          let peer = server.accept()
          defer peer.close()
          ignore(peer.read_until(b"\r\n\r\n", include_delimiter=true))
          peer.write(response)
        }
      })
      let client = Client::new()
      defer client.close()
      let result = client.subscribe_sse(
        "http://127.0.0.1:\{port}/feed",
        max_bytes=256,
        max_responses=2,
        reconnect_delay_ms=25,
        max_reconnect_delay_ms=30000,
        total_timeout_ms=2500,
        on_event=_ => true,
      )
      assert_eq(result.responses, 2)
      assert_eq(result.reason, NoProgress)
      assert_eq(result.cursor, Some("next"))
    })
  })
}
