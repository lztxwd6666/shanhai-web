///|
/// Serve one scripted raw HTTP response on an owned loopback port. The peer
/// reads the client's complete request head first, so tests can assert the
/// exact wire request without relying on scheduling order.
async fn with_sse_loopback(
  response : Bytes,
  body : async (UInt16, Ref[Bytes]) -> Unit,
) -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  let request = Ref(b"")
  @async.with_timeout(5000, async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        let peer = server.accept()
        defer peer.close()
        let head = peer.read_until(b"\r\n\r\n", include_delimiter=true) catch {
          _ => None
        }
        request.val = match head {
          Some(data) => data
          None => b""
        }
        peer.write(response) catch {
          _ => ()
        }
      })
      body(port, request)
    })
  })
}

///|
async test "loopback SSE streams chunked events and sends the cursor" {
  let response = @utf8.encode(
    "HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\n" +
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n" +
    "Content-Encoding: identity\r\nTransfer-Encoding: chunked\r\n\r\n" +
    "13\r\nid: 7\ndata: hello\n\n\r\n" +
    "15\r\nid: next\ndata: done\n\n\r\n" +
    "0\r\n\r\n",
  )
  with_sse_loopback(response, async fn(port, request) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let seen : Array[String] = []
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/events?topic=books",
      max_bytes=8192,
      last_event_id="saved",
      on_event=fn(event) {
        seen.push(event.data)
        true
      },
    )
    assert_true(ended is @sse.EndOfInput)
    assert_eq(cursor, Some("next"))
    assert_eq(seen, ["hello", "done"])
    let expected = @utf8.encode(
      "GET /events?topic=books HTTP/1.1\r\nHost: 127.0.0.1:" +
      port.to_string() +
      "\r\nAccept: text/event-stream\r\nAccept-Encoding: identity\r\n" +
      "Connection: close\r\nLast-Event-ID: saved\r\n\r\n",
    )
    assert_eq(request.val, expected)
  })
}

///|
async test "loopback SSE stops on consumer request and omits an empty cursor" {
  let response = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: TEXT/EVENT-STREAM\r\n" +
    "Transfer-Encoding: chunked\r\n\r\n" +
    "1b\r\ndata: first\n\ndata: second\n\n\r\n0\r\n\r\n",
  )
  with_sse_loopback(response, async fn(port, request) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let seen : Array[String] = []
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/stop",
      max_bytes=8192,
      last_event_id="",
      on_event=fn(event) {
        seen.push(event.data)
        false
      },
    )
    assert_true(ended is @sse.StoppedByConsumer)
    assert_eq(cursor, None)
    assert_eq(seen, ["first"])
    let expected = @utf8.encode(
      "GET /stop HTTP/1.1\r\nHost: 127.0.0.1:" +
      port.to_string() +
      "\r\nAccept: text/event-stream\r\nAccept-Encoding: identity\r\n" +
      "Connection: close\r\n\r\n",
    )
    assert_eq(request.val, expected)
  })
}

///|
async test "loopback SSE rejects malformed response heads and interim floods" {
  let flood = "HTTP/1.1 103 Early Hints\r\nLink: <x>\r\n\r\n".repeat(9) +
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" +
    "Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n"
  let cases : Array[(String, String)] = [
    (
      "HTTP/1.1 404 Not Found\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "expected HTTP/1.1 200 for SSE",
    ),
    (
      "HTTP/1.0 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "expected HTTP/1.1 200 for SSE",
    ),
    (
      "HTTP/1.1 101 Switching Protocols\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "expected HTTP/1.1 200 for SSE",
    ),
    (
      "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "expected one SSE Content-Type",
    ),
    (
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "expected one SSE Content-Type",
    ),
    (
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "expected text/event-stream",
    ),
    (
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "unsupported SSE content encoding",
    ),
    (
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n", "SSE exchange failed",
    ),
    (flood, "too many SSE informational responses"),
  ]
  for (raw, expected_message) in cases {
    with_sse_loopback(@utf8.encode(raw), async fn(port, _request) {
      let client = Client::new().timeout_ms(2000)
      defer client.close()
      let message = try {
        ignore(
          client.consume_sse_once(
            "http://127.0.0.1:\{port}/events",
            max_bytes=8192,
            on_event=fn(_event) { true },
          ),
        )
        ""
      } catch {
        ClientError::Io(message) => message
        _ => "unexpected error variant"
      }
      assert_eq(message, expected_message)
    })
  }
}

///|
async test "loopback SSE rejects invalid targets, cursors, and limits before dialing" {
  let client = Client::new().timeout_ms(2000)
  defer client.close()
  for
    url in [
      "not-a-url", "http://bad host/events", "http://127.0.0.1/events x", "http://127.0.0.1/even\u{00e9}",
      "ftp://127.0.0.1/events",
    ] {
    let refused = try {
      ignore(
        client.consume_sse_once(url, max_bytes=64, on_event=fn(_event) { true }),
      )
      false
    } catch {
      ClientError::BadUrl(_) => true
      _ => false
    }
    assert_true(refused, msg=url)
  }
  let bad_cursor = try {
    ignore(
      client.consume_sse_once(
        "http://127.0.0.1/events",
        max_bytes=64,
        last_event_id="bad\r\nx",
        on_event=fn(_event) { true },
      ),
    )
    false
  } catch {
    ClientError::Io(message) => message == "invalid SSE cursor"
    _ => false
  }
  assert_true(bad_cursor)
  for
    (candidate, budget) in [
      (Client::new().timeout_ms(0), 64),
      (Client::new().max_body_bytes(0L), 64),
      (Client::new(), 0),
    ] {
    let refused = try {
      ignore(
        candidate.consume_sse_once(
          "http://127.0.0.1/events",
          max_bytes=budget,
          on_event=fn(_event) { true },
        ),
      )
      false
    } catch {
      ClientError::Io(message) => message == "invalid SSE exchange limits"
      _ => false
    }
    assert_true(refused)
  }
  let reservation = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let dead_port = reservation.local_addr().port
  reservation.close()
  let refused_connect = try {
    ignore(
      client.consume_sse_once(
        "http://127.0.0.1:\{dead_port}/events",
        max_bytes=64,
        on_event=fn(_event) { true },
      ),
    )
    false
  } catch {
    ClientError::Connect(_) => true
    _ => false
  }
  assert_true(refused_connect)
}

///|
async test "loopback SSE reports body overflow and byte budget with no cursor" {
  let oversized = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" +
    "Transfer-Encoding: chunked\r\n\r\na\r\n0123456789\r\n0\r\n\r\n",
  )
  with_sse_loopback(oversized, async fn(port, _request) {
    let client = Client::new().timeout_ms(2000).max_body_bytes(4L)
    defer client.close()
    let failed = try {
      ignore(
        client.consume_sse_once(
          "http://127.0.0.1:\{port}/events",
          max_bytes=64,
          on_event=fn(_event) { true },
        ),
      )
      false
    } catch {
      ClientError::BodyTooLarge(limit) => limit == 4L
      _ => false
    }
    assert_true(failed)
  })
  let bounded = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" +
    "Transfer-Encoding: chunked\r\n\r\nd\r\ndata: hello\n\n\r\n0\r\n\r\n",
  )
  with_sse_loopback(bounded, async fn(port, _request) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let seen : Array[String] = []
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/events",
      max_bytes=4,
      on_event=fn(event) {
        seen.push(event.data)
        true
      },
    )
    assert_true(ended is @sse.ByteLimitReached)
    assert_eq(cursor, None)
    assert_eq(seen, [])
  })
}

///|
async test "loopback SSE consumes exact fixed-length finite batch" {
  let body = "id: next\ndata: ready\n\nid: unfinished\n"
  let response = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" +
    "Content-Length: " +
    body.length().to_string() +
    "\r\n\r\n" +
    body,
  )
  with_sse_loopback(response, async fn(port, _) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let seen : Array[String] = []
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/events",
      max_bytes=8192,
      on_event=fn(event) {
        seen.push(event.data)
        true
      },
    )
    assert_true(ended is @sse.EndOfInput)
    assert_eq(cursor, Some("next"))
    assert_eq(seen, ["ready"])
  })
}

///|
async test "loopback SSE fixed-length empty response and ordinary budgets" {
  let prefix = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
  with_sse_loopback(@utf8.encode(prefix + "Content-Length: 0\r\n\r\n"), async fn(
    port,
    _,
  ) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/events",
      max_bytes=8192,
      on_event=_ => fail("unexpected event"),
    )
    assert_true(ended is @sse.EndOfInput)
    assert_eq(cursor, None)
  })
  let body = "id: next\ndata: ready\n\n"
  let response = @utf8.encode(
    prefix + "Content-Length: " + body.length().to_string() + "\r\n\r\n" + body,
  )
  with_sse_loopback(response, async fn(port, _) {
    let client = Client::new().timeout_ms(2000).max_body_bytes(10L)
    defer client.close()
    let capped = try {
      ignore(
        client.consume_sse_once(
          "http://127.0.0.1:\{port}/events",
          max_bytes=8192,
          on_event=_ => fail("unexpected event"),
        ),
      )
      false
    } catch {
      ClientError::BodyTooLarge(10L) => true
      _ => false
    }
    assert_true(capped)
  })
  with_sse_loopback(response, async fn(port, _) {
    let client = Client::new().timeout_ms(2000)
    defer client.close()
    let (ended, cursor) = client.consume_sse_once(
      "http://127.0.0.1:\{port}/events",
      max_bytes=body.length(),
      on_event=fn(_) { true },
    )
    assert_true(ended is @sse.ByteLimitReached)
    assert_eq(cursor, None)
  })
}
