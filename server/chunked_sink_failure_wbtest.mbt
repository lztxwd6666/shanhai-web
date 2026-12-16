///|
suberror FixtureChunkWrite

///|
struct ChunkWriteFixture {
  output : @buffer.Buffer
  fail_on : Int32
  mut writes : Int32
  mut closed : Bool
}

///|
impl Transport for ChunkWriteFixture with fn read_some(_self, max_len~) {
  ignore(max_len)
  None
}

///|
impl Transport for ChunkWriteFixture with fn write_all(self, data) {
  self.writes += 1
  if self.writes == self.fail_on {
    raise FixtureChunkWrite
  }
  self.output.write_bytesview(data)
}

///|
impl Transport for ChunkWriteFixture with fn close(self) {
  self.closed = true
}

///|
impl Transport for ChunkWriteFixture with fn peer_addr(_self) {
  None
}

///|
async test "a producer can clean up after a failed write without completing the response" {
  for fail_on in [0, 3] {
    let fixture : ChunkWriteFixture = {
      output: @buffer.Buffer(),
      fail_on,
      writes: 0,
      closed: false,
    }
    let cleaned = @ref.Ref(false)
    let caught = @ref.Ref(false)
    let response = @web.Response::stream(async fn(sink) {
      defer {
        cleaned.val = true
      }
      @web.BodySink::write(sink, b"first")
      @web.BodySink::write(sink, b"second") catch {
        FixtureChunkWrite => caught.val = true
        err => raise err
      }
      @web.BodySink::end(sink)
    })
    let transport : &Transport = fixture
    let step = Connection::new(transport).write_for_driver(
      response,
      @http.Http11,
      @http.Get,
    )
    let wire = @utf8.decode_lossy(fixture.output.to_bytes())
    assert_true(cleaned.val)
    if fail_on == 0 {
      assert_false(caught.val)
      assert_true(step is Written)
      assert_false(fixture.closed)
      assert_true(
        wire.has_suffix("\r\n\r\n5\r\nfirst\r\n6\r\nsecond\r\n0\r\n\r\n"),
      )
    } else {
      assert_true(caught.val)
      assert_true(step is Abandoned)
      assert_true(fixture.closed)
      assert_eq(fixture.writes, 3)
      assert_true(wire.has_suffix("\r\n\r\n5\r\nfirst\r\n"))
    }
  }
}
