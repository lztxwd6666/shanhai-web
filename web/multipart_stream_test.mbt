///|
/// The streaming multipart reader must yield the same parts as the buffered
/// parser, including when the boundary straddles a read boundary.

///|
/// A payload that hands out its bytes in small chunks, so a boundary can split
/// across reads.
fn chunked_payload(data : Bytes, chunk : Int32) -> Payload {
  let mut pos = 0
  Payload::new(
    read=async fn(_max) {
      @async.pause()
      if pos >= data.length() {
        return None
      }
      let take = if data.length() - pos < chunk {
        data.length() - pos
      } else {
        chunk
      }
      let out = data[pos:pos + take].to_owned()
      pos = pos + take
      Some(out)
    },
    remaining=Some(data.length().to_int64()),
  )
}

///|
let stream_body : Bytes = b"--BOUND\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nfirst\r\n--BOUND\r\nContent-Disposition: form-data; name=\"b\"\r\n\r\nsecond\r\n--BOUND--\r\n"

///|
async test "a streaming reader yields every part" {
  let reader = MultipartReader::new(
    chunked_payload(stream_body, 7),
    "multipart/form-data; boundary=BOUND",
  ) catch {
    _ => fail("new")
  }
  let first = reader.next() catch { _ => fail("first") }
  let a = match first {
    Some(p) => p
    None => fail("missing part a")
  }
  assert_eq(a.name, "a")
  assert_eq(a.data, b"first")
  let second = reader.next() catch { _ => fail("second") }
  let b = match second {
    Some(p) => p
    None => fail("missing part b")
  }
  assert_eq(b.name, "b")
  assert_eq(b.data, b"second")
  let at_end = reader.next() catch { _ => fail("end") }
  assert_true(at_end is None)
}

///|
async test "a boundary split across reads is found" {
  // A chunk size of 5 splits `--BOUND` across reads.
  let reader = MultipartReader::new(
    chunked_payload(stream_body, 5),
    "multipart/form-data; boundary=BOUND",
  ) catch {
    _ => fail("new")
  }
  let first = reader.next() catch { _ => fail("first") }
  match first {
    Some(p) => assert_eq(p.data, b"first")
    None => fail("missing")
  }
}

///|
async test "a part over its byte limit is rejected" {
  let big = Bytes::from_array(FixedArray::make(100, b'x'))
  let body = @buffer.Buffer()
  body.write_string_utf8(
    "--B\r\nContent-Disposition: form-data; name=\"f\"\r\n\r\n",
  )
  body.write_bytesview(big)
  body.write_string_utf8("\r\n--B--\r\n")
  let limits = @http.MultipartLimits::new(part_bytes=10, total_bytes=1000L)
  let reader = MultipartReader::new(
    chunked_payload(body.to_bytes(), 32),
    "multipart/form-data; boundary=B",
    limits~,
  ) catch {
    _ => fail("new")
  }
  let r = try {
    ignore(reader.next())
    false
  } catch {
    @http.MultipartError::TooLarge(_) => true
    _ => false
  }
  assert_true(r)
}

///|
async test "streaming a text file preserves its trailing CRLF" {
  let content_type = "multipart/form-data; boundary=BOUND"
  let file = b"first line\r\nsecond line\r\n"
  let body = @buffer.Buffer()
  body.write_bytesview(
    b"--BOUND\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes.txt\"\r\n\r\n",
  )
  body.write_bytesview(file)
  body.write_bytesview(b"\r\n--BOUND--\r\n")
  let reader = MultipartReader::new(
    chunked_payload(body.to_bytes(), 5),
    content_type,
  )
  guard reader.next() is Some(part) else { fail("missing file") }
  assert_eq(part.data, file)
  assert_true(reader.next() is None)
}

///|
async test "streaming multipart skips empty chunks before and between data" {
  let chunks = [
    b"",
    stream_body[:8].to_owned(),
    b"",
    stream_body[8:].to_owned(),
  ]
  let mut pos = 0
  let payload = Payload::new(read=fn(_max) {
    if pos == chunks.length() {
      None
    } else {
      let chunk = chunks[pos]
      pos += 1
      Some(chunk)
    }
  })
  let reader = MultipartReader::new(
    payload, "multipart/form-data; boundary=BOUND",
  )
  guard reader.next() is Some(first) else { fail("missing first part") }
  guard reader.next() is Some(second) else { fail("missing second part") }
  assert_eq(first.data, b"first")
  assert_eq(second.data, b"second")
  assert_true(reader.next() is None)
}

///|
fn capped_multipart_payload() -> Payload {
  let chunks = [stream_body[:12].to_owned(), stream_body[12:13].to_owned()].iter()
  Payload::new(read=_ => chunks.next(), limit=Some(12L))
}

///|
fn upload_request(payload : Payload) -> Request {
  let headers = @http.Headers::new()
  headers.add("Content-Type", "multipart/form-data; boundary=BOUND")
  Request::new(
    @http.Request::new(
      verb=Post,
      target="/upload",
      version=Http11,
      headers~,
      body=b"",
    ),
    [],
  ).with_payload(payload)
}

///|
async test "stream multipart reports the transport's real cap and observed size" {
  let actual = try {
    ignore(upload_request(capped_multipart_payload()).multipart_stream())
    None
  } catch {
    HttpError::PayloadTooLarge(limit~, got~) => Some((limit, got))
    other => raise other
  }
  assert_eq(actual, Some((12L, 13L)))
}

///|
async test "typed multipart reader classifies a capped payload as too large" {
  let reader = MultipartReader::new(
    capped_multipart_payload(),
    "multipart/form-data; boundary=BOUND",
  )
  let actual = try {
    ignore(reader.next())
    None
  } catch {
    @http.MultipartError::TooLarge(detail) => Some(detail)
    other => raise other
  }
  assert_eq(actual, Some("request body too large (limit 12, got 13)"))
}

///|
async test "stream multipart does not turn a transport deadline into a size error" {
  let payload = Payload::new(read=_ => {
    raise HttpError::Status(code=408, message="request timeout")
  })
  let actual = try {
    ignore(upload_request(payload).multipart_stream())
    None
  } catch {
    HttpError::Status(code~, ..) => Some(code)
    other => raise other
  }
  assert_eq(actual, Some(408))
}

///|
async fn count_stream_parts(
  body : Bytes,
  chunk : Int32,
) -> Int32 raise @http.MultipartError {
  let reader = MultipartReader::new(
    chunked_payload(body, chunk),
    "multipart/form-data; boundary=BOUND",
  )
  let mut count = 0
  while reader.next() is Some(_) {
    count += 1
  }
  count
}

///|
async test "stream multipart distinguishes a closed empty form from premature EOF" {
  let content_type = "multipart/form-data; boundary=BOUND"
  // The existing buffered parser accepts a closing-only form. The streaming
  // reader must not try to parse a part after recognizing the closing marker.
  for body in [b"--BOUND--", b"--BOUND--\r\n"] {
    assert_eq(@http.parse(body, content_type).length(), 0)
    for chunk in [1, 5, 32] {
      assert_eq(count_stream_parts(body, chunk), 0)
    }
  }
}

///|
async test "stream multipart rejects incomplete opening and closing delimiters" {
  let content_type = "multipart/form-data; boundary=BOUND"
  // Missing or incomplete delimiter in a short form, including a body
  // truncated immediately after its final part.
  for
    body in [
      b"",
      b"--BOUND",
      b"--BOUND-",
      stream_body[:stream_body.length() - 4].to_owned(),
      stream_body[:stream_body.length() - 3].to_owned(),
    ] {
    let buffered_rejected = try {
      ignore(@http.parse(body, content_type))
      false
    } catch {
      @http.MultipartError::Malformed(_) => true
      err => raise err
    }
    assert_true(buffered_rejected)
    for chunk in [1, 5, 32] {
      let streaming_rejected = try {
        ignore(count_stream_parts(body, chunk))
        false
      } catch {
        @http.MultipartError::Malformed(_) => true
        err => raise err
      }
      assert_true(streaming_rejected)
    }
  }
}

///|
async test "buffered and streaming multipart preserve midline boundary text identically" {
  let body = b"--Catalog\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes.txt\"\r\nContent-Type: text/plain\r\n\r\nmaps--Catalog\r\n\r\n--Catalog--\r\n"
  let content_type = "multipart/form-data; boundary=Catalog"
  let reader = MultipartReader::new(chunked_payload(body, 5), content_type)
  guard reader.next() is Some(streamed) else { fail("missing streamed file") }
  assert_eq(streamed.data, b"maps--Catalog\r\n")
  assert_true(reader.next() is None)
  let buffered = @http.parse(body, content_type)
  assert_eq(buffered.length(), 1)
  assert_eq(buffered[0].name, streamed.name)
  assert_eq(buffered[0].filename, streamed.filename)
  assert_eq(buffered[0].content_type, streamed.content_type)
  assert_eq(buffered[0].data, streamed.data)
}

///|
async test "quoted multipart display filenames agree between buffered and streamed parsing" {
  let body = b"--Q\r\nContent-Disposition: form-data; name=\"file\"; filename=\"Field \\\"Notes\\\".txt\"\r\nContent-Type: text/plain\r\n\r\nnotes\r\n--Q--\r\n"
  let content_type = "multipart/form-data; boundary=Q"
  let reader = MultipartReader::new(chunked_payload(body, 3), content_type)
  guard reader.next() is Some(streamed) else { fail("missing streamed file") }
  assert_eq(streamed.filename, Some("Field \"Notes\".txt"))
  assert_true(reader.next() is None)
  let buffered = @http.parse(body, content_type)
  assert_eq(buffered.length(), 1)
  assert_eq(buffered[0].name, streamed.name)
  assert_eq(buffered[0].filename, streamed.filename)
  assert_eq(buffered[0].content_type, streamed.content_type)
  assert_eq(buffered[0].data, streamed.data)
  assert_eq(streamed.name, "file")
  assert_eq(streamed.content_type, Some("text/plain"))
  assert_eq(streamed.data, b"notes")
}

///|
async test "multipart opening ignores midline preamble text across reads" {
  let body = b"Upload uses --BOUND\r\n" + stream_body
  let content_type = "multipart/form-data; boundary=BOUND"
  for chunk in [1, 2, 5, 7, 32, 256] {
    let reader = MultipartReader::new(
      chunked_payload(body, chunk),
      content_type,
    )
    guard reader.next() is Some(first) else { fail("missing first part") }
    guard reader.next() is Some(second) else { fail("missing second part") }
    assert_eq(first.name, "a")
    assert_eq(first.data, b"first")
    assert_eq(second.name, "b")
    assert_eq(second.data, b"second")
    assert_true(reader.next() is None)
  }
}
