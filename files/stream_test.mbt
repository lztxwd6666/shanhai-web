///|
/// A file larger than the streaming threshold is written to the peer as it is
/// read, so the memory one request holds does not grow with the file. These
/// tests exercise the handler directly: the driver is covered by the server
/// package, which cannot depend on `files`.

///|
/// A sink that records what a producer wrote.
struct RecordingSink {
  mut total : Int32
  mut max_chunk : Int32
  bytes : @buffer.Buffer
}

///|
fn RecordingSink::new() -> RecordingSink {
  { total: 0, max_chunk: 0, bytes: @buffer.Buffer(), }
}

///|
impl @web.BodySink for RecordingSink with fn write(self, data) {
  self.total = self.total + data.length()
  if data.length() > self.max_chunk {
    self.max_chunk = data.length()
  }
  self.bytes.write_bytesview(data)
}

///|
impl @web.BodySink for RecordingSink with fn end(_self) {

}

///|
async fn stream_fixture_dir() -> String {
  let dir = @fs.tmpdir(prefix="shanhai-files-stream-")
  @fs.mkdir(dir, recursive=true) catch {
    _ => ()
  }
  dir
}

///|
/// A file of `size` bytes with predictable content.
async fn write_sized_file(path : String, size : Int64) -> Unit {
  let block = @utf8.encode("0123456789abcdef")
  let out = @buffer.Buffer()
  let mut written = 0L
  while written < size {
    out.write_bytesview(block)
    written = written + 16L
  }
  @fs.write_binary(path, out.to_bytes()) catch {
    _ => fail("write file")
  }
}

///|
fn get_request(target : String) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=Get,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
fn range_request(target : String, range : String) -> @web.Request {
  let h = @http.Headers::new()
  h.add("Range", range)
  @web.Request::new(
    @http.Request::new(
      verb=Get,
      target~,
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
/// Run the producer of a streamed response into a recording sink.
async fn drain(res : @web.Response) -> RecordingSink {
  let sink = RecordingSink::new()
  match res.take_stream() {
    Some(produce) => produce(sink)
    None => fail("expected a producer")
  }
  sink
}

///|
/// The default threshold is one mebibyte.
test "the default stream threshold is one mebibyte" {
  assert_eq(FilesConfig::new("/srv/www").stream_threshold, 1048576L)
}

///|
/// A file over the threshold is a stream: the handler holds no body, and the
/// declared length is the size of the file.
async test "a large file is a sized stream in bounded chunks" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 3L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  let res = handler(get_request("/big.bin"))
  assert_eq(res.inner().status().code, 200)
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(size))
  match res.inner().body() {
    @http.Body::Empty => ()
    @http.Body::Bytes(_) => fail("a streamed response holds no body")
  }
  let sink = drain(res)
  assert_eq(sink.total, size.to_int())
  assert_true(sink.max_chunk <= 65536, msg="a chunk was larger than 64 KiB")
  assert_eq(sink.bytes.length(), size.to_int())
  let on_disk = @fs.read_binary(dir + "/big.bin") catch {
    _ => fail("read file")
  }
  assert_eq(sink.bytes.to_bytes(), on_disk)
}

///|
/// The length of a streamed file travels in the response, not in a header:
/// the driver synthesizes `Content-Length` from it, and a header of its own
/// would put two lengths on the wire.
async test "a streamed file carries no Content-Length header" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 3L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  let res = handler(get_request("/big.bin"))
  assert_eq(res.inner().headers().get("content-length"), None)
  let ranged = handler(range_request("/big.bin", "bytes=0-"))
  assert_eq(ranged.inner().headers().get("content-length"), None)
}

///|
/// A range over the threshold is streamed too, with the range headers the
/// client needs.
async test "an open-ended range above the threshold is a sized 206" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 3L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  let res = handler(range_request("/big.bin", "bytes=100-"))
  assert_eq(res.inner().status().code, 206)
  assert_eq(
    res.inner().headers().get("content-range"),
    Some("bytes 100-\{size - 1L}/\{size}"),
  )
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(size - 100L))
  let sink = drain(res)
  assert_eq(sink.total, (size - 100L).to_int())
  assert_true(sink.max_chunk <= 65536, msg="a chunk was larger than 64 KiB")
}

///|
/// A file under the threshold stays buffered: a buffered body can be
/// compressed on the way out, and it costs one allocation.
async test "a file below the threshold stays buffered" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  @fs.write_text(dir + "/small.txt", "0123456789") catch {
    _ => fail("write file")
  }
  let handler = files(FilesConfig::new(dir))
  let res = handler(get_request("/small.txt"))
  assert_false(res.is_streaming())
  assert_eq(res.stream_length(), None)
  assert_eq(res.inner().body().bytes_of(), b"0123456789")
}

///|
/// The threshold is the largest size that is buffered: a file of exactly the
/// threshold is still buffered, and one byte more streams.
async test "a file exactly at the threshold stays buffered" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 1024L
  write_sized_file(dir + "/exact.bin", size)
  let base = FilesConfig::new(dir)
  let handler = files({ ..base, stream_threshold: size, })
  let res = handler(get_request("/exact.bin"))
  assert_false(res.is_streaming())
  assert_eq(res.stream_length(), None)
  assert_eq(res.inner().body().bytes_of().length(), size.to_int())
}

///|
/// A threshold of zero streams every non-empty body.
async test "threshold 0 streams every non-empty body" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  @fs.write_text(dir + "/one.txt", "x") catch {
    _ => fail("write file")
  }
  let base = FilesConfig::new(dir)
  let handler = files({ ..base, stream_threshold: 0L, })
  let res = handler(get_request("/one.txt"))
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(1L))
  let sink = drain(res)
  assert_eq(sink.total, 1)
}

///|
/// The requested parts together are longer than the threshold. A multipart
/// body cannot be streamed without knowing its boundary before the first
/// byte, so the whole representation is sent instead — a server may ignore a
/// Range (RFC 9110 §14.2). The full file is streamed, so the memory one
/// request holds is still bounded.
async test "an oversized multipart request falls back to a full 200" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 3L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  let res = handler(
    range_request("/big.bin", "bytes=0-1048575,1048576-2097151,2097152-3145727"),
  )
  assert_eq(res.inner().status().code, 200)
  assert_true(res.is_streaming())
  assert_eq(res.stream_length(), Some(size))
  let sink = drain(res)
  assert_true(sink.max_chunk <= 65536, msg="a chunk was larger than 64 KiB")
  assert_eq(sink.total, size.to_int())
}

///|
/// A conditional request is answered before the body is chosen, so a large
/// file is still a 304 and not a stream.
async test "a conditional GET on a large file is a 304 and not a stream" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 3L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  let first = handler(get_request("/big.bin"))
  let etag = first.inner().headers().get("etag").unwrap_or("")
  let h = @http.Headers::new()
  h.add("If-None-Match", etag)
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/big.bin",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let second = handler(req)
  assert_eq(second.inner().status().code, 304)
  assert_false(second.is_streaming())
}

///|
/// The producer owns the file handle. Count only handles for this fixture:
/// unrelated runtime files and sockets may open while async tests are running.
async test "streaming a large file repeatedly leaks no descriptors" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let path = dir + "/big.bin"
  let size = 3L * 1024L * 1024L
  write_sized_file(path, size)
  let fixture = @fs.realpath(path)
  let handler = files(FilesConfig::new(dir))
  // Linux exposes descriptor targets; keep the streaming soak on platforms
  // where /proc is unavailable.
  let has_fd_probe = match fixture_fd_count(fixture) {
    None => false
    Some(before) => {
      assert_eq(before, 0)
      let other_path = dir + "/other.txt"
      @fs.write_text(other_path, "unrelated file")
      let other = @fs.open(other_path, mode=@fs.ReadOnly)
      defer other.close()
      assert_eq(fixture_fd_count(fixture), Some(0))
      let held = @fs.open(path, mode=@fs.ReadOnly)
      defer held.close()
      // Positive control: a probe that silently misses all handles is broken.
      assert_eq(fixture_fd_count(fixture), Some(1))
      true
    }
  }
  let mut ran = 0
  for _ in 0..<40 {
    let sink = drain(handler(get_request("/big.bin")))
    assert_eq(sink.total, size.to_int())
    ran = ran + 1
  }
  assert_eq(ran, 40)
  if has_fd_probe {
    assert_eq(
      fixture_fd_count(fixture),
      Some(0),
      msg="streaming left the fixture file open",
    )
  }
}

///|
/// Count descriptors that resolve to the canonical fixture path.
async fn fixture_fd_count(fixture : String) -> Int32? {
  let entries = @fs.readdir("/proc/self/fd") catch { _ => return None }
  let mut count = 0
  for entry in entries {
    // An unrelated descriptor may have closed since readdir; sockets and
    // other non-file descriptors need not resolve to a filesystem path.
    let target = @fs.realpath("/proc/self/fd/" + entry) catch { _ => continue }
    if target == fixture {
      count = count + 1
    }
  }
  Some(count)
}

///|
/// The same producer, many times over, on every platform.
async test "repeated streaming requests all succeed" {
  let dir = stream_fixture_dir()
  defer @fs.remove(dir, recursive=true)
  let size = 2L * 1024L * 1024L
  write_sized_file(dir + "/big.bin", size)
  let handler = files(FilesConfig::new(dir))
  for _ in 0..<200 {
    let res = handler(get_request("/big.bin"))
    assert_true(res.is_streaming())
    let sink = drain(res)
    assert_eq(sink.total, size.to_int())
  }
}
