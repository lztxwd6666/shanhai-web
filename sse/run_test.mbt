///|
/// SSE stream driving and concurrency.
///
/// SE3: two producers (an application task and the heartbeat) share one sink.
/// `BodySink::write` may suspend mid-write, so without an internal lock the
/// bytes of two events interleave on the wire. The test sink yields between
/// bytes to make that happen deterministically.
///
/// SE1: `Stream::run` owns the loop: it runs the producer and emits heartbeat
/// comments on an interval, and it stops as soon as a write reports the peer is
/// gone instead of spinning against a dead connection.

///|
/// A sink that yields between bytes, modelling a transport write that suspends
/// mid-frame. Two concurrent `write` calls interleave unless they are serialized.
struct SlowSink {
  out : @buffer.Buffer
  mut writes : Int32
}

///|
fn SlowSink::new() -> SlowSink {
  { out: @buffer.Buffer(), writes: 0, }
}

///|
fn SlowSink::text(self : SlowSink) -> String {
  @utf8.decode_lossy(self.out.to_bytes())
}

///|
pub impl @web.BodySink for SlowSink with fn write(self, data) {
  self.writes = self.writes + 1
  for i in 0..<data.length() {
    self.out.write_byte(data[i])
    @async.pause()
  }
}

///|
pub impl @web.BodySink for SlowSink with fn end(_self) {
  ()
}

///|
/// A sink that accepts a number of writes and then starts raising, modelling a
/// peer that disconnects mid-stream.
struct FailingSink {
  mut remaining : Int32
  out : @buffer.Buffer
}

///|
fn FailingSink::new(remaining : Int32) -> FailingSink {
  { remaining, out: @buffer.Buffer(), }
}

///|
pub impl @web.BodySink for FailingSink with fn write(self, data) {
  if self.remaining <= 0 {
    raise Failure("peer closed")
  }
  self.remaining = self.remaining - 1
  self.out.write_bytesview(data)
}

///|
pub impl @web.BodySink for FailingSink with fn end(_self) {
  raise Failure("peer closed")
}

///|
async test "concurrent sends never interleave two events" {
  let sink = SlowSink::new()
  let stream = Stream::new(sink)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      for i in 0..<5 {
        ignore(stream.try_send(Event::new(data="aaaaaaaaaa\{i.to_string()}")))
      }
    })
    group.spawn_bg(() => {
      for i in 0..<5 {
        ignore(stream.try_send(Event::new(data="bbbbbbbbbb\{i.to_string()}")))
      }
    })
  })
  // Every event is `data: <payload>\n\n`; if writes interleaved, a chunk
  // boundary would fall inside another event and this split would see a
  // fragment without the terminator.
  let text = sink.text()
  let events = []
  let mut start = 0
  let mut i = 0
  while i + 1 < text.length() {
    if text.code_unit_at(i) == 0x0A && text.code_unit_at(i + 1) == 0x0A {
      events.push(text[start:i + 2])
      start = i + 2
      i = i + 2
    } else {
      i = i + 1
    }
  }
  assert_eq(events.length(), 10)
  // Each event must be one intact payload. With the internal lock the slow
  // sink's byte-by-byte writes cannot be interrupted, so no event carries a
  // fragment of the other producer's payload.
  let mut a = 0
  let mut b = 0
  for e in events {
    assert_true(e.has_prefix("data: "), msg=e)
    assert_true(e.has_suffix("\n\n"), msg=e)
    let body = e[6:e.length() - 2]
    assert_eq(body.length(), 11, msg=e.to_owned())
    if body.has_prefix("aaaaaaaaaa") {
      a = a + 1
    } else if body.has_prefix("bbbbbbbbbb") {
      b = b + 1
    } else {
      fail("interleaved event: " + e.to_owned())
    }
  }
  assert_eq(a, 5)
  assert_eq(b, 5)
}

///|
async test "run emits heartbeats while the producer is idle" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  let producer = async fn(s : Stream) {
    s.send(Event::new(data="one"))
    // Idle long enough for several heartbeats.
    @async.sleep(150)
  }
  @async.with_timeout(2_000, async fn() {
    stream.run(producer, heartbeat_interval_ms=20)
  }) catch {
    _ => fail("run did not return after the producer finished")
  }
  let mut heartbeats = 0
  let mut events = 0
  for chunk in sink.chunks {
    let text = @utf8.decode_lossy(chunk)
    if text.has_prefix(": ") {
      heartbeats = heartbeats + 1
    } else {
      events = events + 1
    }
  }
  assert_eq(events, 1)
  assert_true(
    heartbeats >= 2,
    msg="heartbeats=\{heartbeats.to_string()} chunks=\{sink.chunks.length().to_string()}",
  )
}

///|
async test "run returns when the producer finishes" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  let producer = async fn(s : Stream) { s.send(Event::new(data="only")) }
  @async.with_timeout(1_000, async fn() {
    stream.run(producer, heartbeat_interval_ms=20)
  }) catch {
    _ => fail("run did not return")
  }
  assert_eq(sink.chunks.length(), 1)
}

///|
async test "run stops when the sink disconnects" {
  // The producer keeps producing; the heartbeat notices the dead sink and ends
  // the run instead of leaving the producer to loop forever.
  let sink = FailingSink::new(0)
  let stream = Stream::new(sink)
  let mut produced = 0
  let producer = async fn(_s : Stream) {
    for ;; {
      @async.sleep(5)
      produced = produced + 1
      // Deliberately ignore the outcome, as a naive producer would.
    }
  }
  @async.with_timeout(1_000, async fn() {
    stream.run(producer, heartbeat_interval_ms=20)
  }) catch {
    _ => fail("run did not stop after the sink disconnected")
  }
}

///|
async test "run stops when the producer observes Disconnected" {
  let sink = FailingSink::new(0)
  let stream = Stream::new(sink)
  let producer = async fn(s : Stream) {
    match s.try_send(Event::new(data="x")) {
      Disconnected => return
      Sent => fail("expected Disconnected")
    }
  }
  @async.with_timeout(1_000, async fn() {
    stream.run(producer, heartbeat_interval_ms=20)
  }) catch {
    _ => fail("run did not return")
  }
}

///|
async test "run with heartbeats disabled only runs the producer" {
  let sink = ChunkSink::new()
  let stream = Stream::new(sink)
  let producer = async fn(s : Stream) {
    s.send(Event::new(data="one"))
    @async.sleep(60)
  }
  @async.with_timeout(1_000, async fn() {
    stream.run(producer, heartbeat_interval_ms=0)
  }) catch {
    _ => fail("run did not return")
  }
  assert_eq(sink.chunks.length(), 1)
}

///|
struct FinishingSink {
  slow : SlowSink
  mut ends : Int32
  mut at_end : String
}

///|
pub impl @web.BodySink for FinishingSink with fn write(self, data) {
  @web.BodySink::write(self.slow, data)
}

///|
pub impl @web.BodySink for FinishingSink with fn end(self) {
  self.ends = self.ends + 1
  self.at_end = self.slow.text()
}

///|
async test "finish waits for an in-flight event before ending the sink once" {
  let sink = { slow: SlowSink::new(), ends: 0, at_end: "", }
  let stream = Stream::new(sink)
  @async.with_task_group(group => {
    group.spawn_bg(() => stream.send(Event::new(data="one")))
    while sink.slow.writes == 0 {
      @async.pause()
    }
    stream.finish()
    stream.finish()
  })
  assert_eq(sink.at_end, "data: one\n\n")
  assert_eq(sink.ends, 1)
}

///|
/// A sink that stalls after writing a prefix of an ordinary heartbeat.
struct GatedHeartbeatSink {
  started : @async.Semaphore
  release : @async.Semaphore
  written : @buffer.Buffer
  mut ends : Int32
}

///|
fn GatedHeartbeatSink::new() -> GatedHeartbeatSink {
  {
    started: @async.Semaphore::Semaphore(1, initial_value=0),
    release: @async.Semaphore::Semaphore(1, initial_value=0),
    written: @buffer.Buffer(),
    ends: 0,
  }
}

///|
pub impl @web.BodySink for GatedHeartbeatSink with fn write(self, data) {
  self.written.write_byte(data[0])
  self.started.release()
  self.release.acquire()
  self.written.write_bytesview(data[1:])
}

///|
pub impl @web.BodySink for GatedHeartbeatSink with fn end(self) {
  self.ends = self.ends + 1
}

///|
async test "response does not report success after interrupting a heartbeat write" {
  let sink = GatedHeartbeatSink::new()
  let res = response(_ => sink.started.acquire(), heartbeat_interval_ms=1)
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  let failed = try {
    @async.with_timeout(1_000, () => produce(sink))
    false
  } catch {
    Failure(message) => message == "SSE heartbeat write interrupted"
    err => raise err
  }
  assert_true(
    failed,
    msg="partial heartbeat was reported as a complete response",
  )
  assert_eq(sink.written.to_bytes(), b":")
  assert_eq(sink.ends, 0)
}

///|
async test "response still ends normally when no heartbeat write started" {
  let sink = ChunkSink::new()
  let res = response(
    stream => stream.send(Event::new(data="done")),
    heartbeat_interval_ms=15_000,
  )
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  @async.with_timeout(1_000, () => produce(sink))
  assert_eq(sink.chunks, [b"data: done\n\n"])
  assert_true(sink.ended)
}

///|
async test "external cancellation still interrupts a stalled heartbeat" {
  let sink = GatedHeartbeatSink::new()
  let done = @async.Semaphore::Semaphore(1, initial_value=0)
  let res = response(_ => done.acquire(), heartbeat_interval_ms=1)
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  @async.with_timeout(1_000, () => {
    @async.with_task_group(group => {
      let running = group.spawn(() => produce(sink), allow_failure=true)
      sink.started.acquire()
      running.cancel()
      let cancelled = try {
        running.wait()
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
    })
  })
  assert_eq(sink.written.to_bytes(), b":")
  assert_eq(sink.ends, 0)
}

///|
async test "explicit finish stops heartbeats without cancelling producer cleanup" {
  let sink = ChunkSink::new()
  let mut cleaned_up = false
  let res = response(
    async fn(stream) {
      stream.send(Event::new(data="done"))
      stream.finish()
      assert_true(sink.ended)
      // Leave time for the next heartbeat to observe the closed sink.
      @async.sleep(50)
      cleaned_up = true
    },
    heartbeat_interval_ms=1,
  )
  guard res.take_stream() is Some(produce) else { fail("not a stream") }
  @async.with_timeout(1_000, () => produce(sink))
  assert_true(
    cleaned_up,
    msg="heartbeat cancelled producer cleanup after finish",
  )
  assert_eq(sink.chunks, [b"data: done\n\n"])
}
