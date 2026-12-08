///|
/// Flow-control and lifecycle tests for the HTTP/2 connection state machine.
/// They feed raw frames into `Http2Conn` and assert on the events it produces.

///|
fn flow_request_headers() -> Bytes {
  encode_fields([
    Field::{ name: ":method", value: "GET", },
    Field::{ name: ":scheme", value: "http", },
    Field::{ name: ":path", value: "/", },
    Field::{ name: ":authority", value: "a", },
  ])
}

///|
fn flow_preface(settings : Array[Setting]) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(client_preface())
  encode_frame(out, FrameType::Settings, 0, 0, encode_settings(settings))
  out.to_bytes()
}

///|
fn flow_headers(stream_id : Int32) -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Headers,
    flag_end_headers() | flag_end_stream(),
    stream_id,
    flow_request_headers(),
  )
  out.to_bytes()
}

///|
/// HEADERS without END_STREAM, so DATA frames follow.
fn flow_headers_open(stream_id : Int32) -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Headers,
    flag_end_headers(),
    stream_id,
    flow_request_headers(),
  )
  out.to_bytes()
}

///|
/// A header block is capped even when it arrives in a single HEADERS frame with
/// END_HEADERS set. The CONTINUATION path has its own cap, but a peer that
/// never fragments must hit the same limit before the decoder allocates.
test "a single oversized HEADERS block is rejected" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  let _ = conn.next() catch { _ => fail("settings") }
  // A single literal header field, large enough to exceed the 64 KiB block cap.
  // The frame itself is legal (the fragment is under the 16 KiB frame size),
  // so the block, not the frame, is the thing under test.
  let big = Bytes::from_array(FixedArray::make(max_header_block, b'x'))
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Headers,
    flag_end_headers() | flag_end_stream(),
    1,
    big,
  )
  conn.feed(out.to_bytes())
  let failed = Ok(conn.next()) catch {
    Http2Error::Connection(_, _) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match failed {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
/// A connection survives more than `max_concurrent` completed streams: the
/// stream must be dropped once both sides are done (RFC 9113 §5.1).
test "completed streams do not exhaust the concurrency limit" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  let _ = conn.next() catch { _ => fail("settings") }
  let mut id = 1
  while id <= 250 {
    conn.feed(flow_headers(id))
    let event = conn.next() catch { _ => fail("stream \{id} was refused") }
    match event {
      Some(Event::Headers(_)) => ()
      _ => fail("expected headers on stream \{id}")
    }
    conn.finish_stream(id)
    id = id + 2
  }
}

///|
/// Send credit is the minimum of both windows and is replenished by
/// WINDOW_UPDATE and by a SETTINGS initial-window change.
test "send credit follows both windows" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  let _ = conn.next() catch { _ => fail("settings") }
  conn.feed(flow_headers(1))
  let _ = conn.next() catch { _ => fail("headers") }
  assert_eq(conn.send_credit(1), 65535)
  conn.consume_send(1, 1000)
  assert_eq(conn.send_credit(1), 64535)
  // A stream WINDOW_UPDATE restores only the stream window; the connection
  // window still caps the credit.
  conn.feed(window_update_frame(1, 1000))
  let _ = conn.next() catch { _ => fail("window update") }
  assert_eq(conn.send_credit(1), 64535)
  // A connection WINDOW_UPDATE (stream 0) restores the connection window.
  conn.feed(window_update_frame(0, 1000))
  let _ = conn.next() catch { _ => fail("conn window update") }
  assert_eq(conn.send_credit(1), 65535)
  // The peer lowering INITIAL_WINDOW_SIZE shrinks every open stream.
  let buf = @buffer.Buffer()
  encode_frame(
    buf,
    FrameType::Settings,
    0,
    0,
    encode_settings([
      Setting::{ id: setting_initial_window_size(), value: 100, },
    ]),
  )
  conn.feed(buf.to_bytes())
  let _ = conn.next() catch { _ => fail("settings 2") }
  assert_eq(conn.send_credit(1), 100)
}

///|
/// The inbound frame limit is the one *we* advertised, not the one the peer
/// advertises for us. A 16385-byte DATA frame is a FRAME_SIZE_ERROR even if
/// the peer said its own max frame size is larger.
test "inbound frames are bounded by our own SETTINGS" {
  let conn = Http2Conn::new()
  conn.feed(
    flow_preface([Setting::{ id: setting_max_frame_size(), value: 32768, }]),
  )
  let _ = conn.next() catch { _ => fail("settings") }
  conn.feed(flow_headers(1))
  let _ = conn.next() catch { _ => fail("headers") }
  conn.feed(
    encode_data(
      1,
      Bytes::from_array(FixedArray::make(16385, b'x')),
      end_stream=false,
    ),
  )
  let failed = Ok(conn.next()) catch {
    Http2Error::Connection(_, _) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match failed {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
/// The peer's MAX_CONCURRENT_STREAMS bounds streams we initiate; a server
/// initiates none, so it must not shrink the limit it enforces on inbound
/// streams.
test "peer MAX_CONCURRENT_STREAMS does not throttle inbound streams" {
  let conn = Http2Conn::new()
  conn.feed(
    flow_preface([Setting::{ id: setting_max_concurrent_streams(), value: 1, }]),
  )
  let _ = conn.next() catch { _ => fail("settings") }
  conn.feed(flow_headers(1))
  conn.feed(flow_headers(3))
  let a = conn.next() catch { _ => fail("stream 1 refused") }
  let b = conn.next() catch { _ => fail("stream 3 refused") }
  match (a, b) {
    (Some(Event::Headers(_)), Some(Event::Headers(_))) => ()
    _ => fail("expected two headers events")
  }
  conn.finish_stream(1)
  conn.finish_stream(3)
}

///|
/// A request body larger than the 64 KiB receive window must not trip a
/// flow-control error when the consumer replenishes as it reads. Without the
/// per-stream replenish, the fifth 16 KiB frame fails.
test "a body over 64 KiB is fine when consumed incrementally" {
  let conn = Http2Conn::new()
  conn.feed(flow_preface([]))
  let _ = conn.next() catch { _ => fail("settings") }
  conn.feed(flow_headers_open(1))
  let _ = conn.next() catch { _ => fail("headers") }
  let chunk = Bytes::from_array(FixedArray::make(16384, b'x'))
  let mut sent = 0
  while sent < 5 * 16384 {
    conn.feed(encode_data(1, chunk, end_stream=false))
    let event = conn.next() catch {
      _ => fail("flow control rejected at \{sent}")
    }
    match event {
      Some(Event::Data(data~, ..)) =>
        ignore(conn.consume_received(data.length(), stream_id=1))
      _ => fail("expected data")
    }
    sent = sent + 16384
  }
  conn.feed(encode_data(1, b"z", end_stream=true))
  let last = conn.next() catch { _ => fail("final data") }
  match last {
    Some(Event::Data(end~, ..)) => assert_true(end)
    _ => fail("expected final data")
  }
}
