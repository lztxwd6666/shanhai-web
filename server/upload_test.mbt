///|
/// A handler should see only content bytes, whether or not the sender knows
/// the size. Let the normal service boundary translate framing errors.
fn echo_upload(req : @web.Request) -> @web.Payload raise {
  guard req.body_stream() is Some(payload) else {
    raise Failure("expected a streamed request")
  }
  payload
}

///|
fn upload_app() -> @web.App {
  @web.App::new()
  .try_post(
    "/upload",
    req => {
      let body = echo_upload(req).read_all(limit=4096)
      @web.Response::bytes(body)
    },
    streaming=true,
    body_limit=11L,
  )
  .try_get("/ready", _ => @web.Response::text("ready"))
}

///|
let upload_head = b"POST /upload HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n"

///|
let upload_chunks = b"5;part=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Sum: ok\r\n\r\n"

///|
async test "streaming decodes chunks and trailers and leaves the next request for the driver" {
  let (out, _) = drive(
    upload_app(),
    upload_head + upload_chunks + b"GET /ready HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let text = @utf8.decode_lossy(out)
  assert_true(text.contains("\r\n\r\nhello worldHTTP/1.1 200 OK\r\n"), msg=text)
  assert_true(text.has_suffix("\r\n\r\nready"), msg=text)
}

///|
async test "a streaming route accepts fragmented chunk metadata at the exact decoded cap" {
  let drip = DripTransport::new(upload_head + upload_chunks)
  serve_connection(upload_app(), Connection::new(drip), Config::new())
  let text = @utf8.decode_lossy(drip.output.to_bytes())
  assert_true(text.has_suffix("\r\n\r\nhello world"), msg=text)
}

///|
async test "a streaming upload is incremental even inside a single chunk" {
  let source = Chunked::{
    data: b"a\r\nabcdefghij\r\n0\r\n\r\n",
    pos: 0,
    chunk: 4,
  }
  let payload = Connection::new(source).stream_body(@http.Framing::Chunked)
  assert_eq(payload.read(max_len=2), Some(b"a"))
  assert_eq(source.pos, 4)
  assert_eq(payload.read(max_len=2), Some(b"bc"))
  assert_eq(payload.read_all(limit=7), b"defghij")
  assert_true(payload.is_exhausted())
  assert_eq(payload.read(), None)
}

///|
async test "a streamed body that ends before its declared length is not a successful upload" {
  let (out, _) = drive(
    upload_app(),
    b"POST /upload HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhel",
  )
  assert_true(@utf8.decode_lossy(out).has_prefix("HTTP/1.1 400 "))
}

///|
async test "every incomplete chunked upload prefix is a read error" {
  for n in 0..<upload_chunks.length() {
    let source = ScriptedTransport::new(upload_chunks[:n].to_owned())
    let payload = Connection::new(source).stream_body(@http.Framing::Chunked)
    let failed = try {
      ignore(payload.read_all(limit=1024))
      false
    } catch {
      @http.BodyError::BadChunkSize(_) => true
      _ => fail("wrong read error at prefix \{n}")
    }
    assert_true(failed, msg="prefix \{n}")
    assert_false(payload.is_exhausted())
  }
}

///|
async test "a streamed upload cap applies across all chunks" {
  let (out, _) = drive(
    upload_app(),
    upload_head + b"5\r\nhello\r\n7\r\n world!\r\n0\r\n\r\n",
  )
  assert_true(@utf8.decode_lossy(out).has_prefix("HTTP/1.1 413 "))
}

///|
async test "an early return from an upload closes rather than waiting on the rest of the body" {
  let app = @web.App::new().try_post(
    "/upload",
    req => {
      ignore(echo_upload(req).read(max_len=1))
      @web.Response::text("done")
    },
    streaming=true,
  )
  let (out, _) = drive(
    app, b"POST /upload HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let text = @utf8.decode_lossy(out)
  assert_true(text.contains("Connection: close\r\n"), msg=text)
  assert_true(text.has_suffix("\r\n\r\ndone"), msg=text)
}

///|
/// A read deadline applies to streamed and buffered routes alike.
async test "a streamed upload that stops before EOF times out with 408" {
  let source = StallAfter::new(upload_head + b"5\r\nhel")
  let config = Config::new().body_timeout_ms(40)
  serve_connection(upload_app(), Connection::new(source), config)
  let text = @utf8.decode_lossy(source.written.to_bytes())
  assert_true(text.has_prefix("HTTP/1.1 408 "), msg=text)
}
