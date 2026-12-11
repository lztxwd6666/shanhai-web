///|
/// A streamed response must reach the wire as chunked frames, in order, and be
/// terminated by the zero chunk.
async test "streamed body is chunked on the wire" {
  let app = @web.App::new()
  let app = app.get("/sse", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"one")
      @web.BodySink::write(sink, b"two")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sse HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  // The governing header must be in the head, before the blank line. A header
  // written after it lands in the body and the client reads the chunk framing
  // as payload.
  let head = match out.find("\r\n\r\n") {
    Some(i) => out[:i]
    None => out
  }
  assert_true(head.contains("Transfer-Encoding: chunked\r\n"))
  assert_true(out.contains("3\r\none\r\n"))
  assert_true(out.contains("3\r\ntwo\r\n"))
  assert_true(out.has_suffix("0\r\n\r\n"))
}

///|
async test "HEAD drops a streamed body" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"never")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"HEAD /s HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  assert_false(out.contains("never"))
}

///|
async test "streamed response carries exactly one Transfer-Encoding" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) { @web.BodySink::end(sink) })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /s HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  let count = out.split("Transfer-Encoding:").count() - 1
  assert_eq(count, 1)
  // TE and CL are mutually exclusive (RFC 9112 §6.1). The driver puts TE in the
  // serializer's `extra` list, which the old `Content-Length` check could not
  // see, so a streamed response also advertised `Content-Length: 0`.
  assert_false(out.contains("Content-Length"))
}

///|
async test "an HTTP/1.0 peer does not receive chunked framing" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"plain")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /s HTTP/1.0\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  assert_false(out.contains("Transfer-Encoding"))
  assert_true(out.has_suffix("plain"))
}

///|
/// Count the occurrences of `name` in a serialized head.
fn count_field(head : StringView, name : String) -> Int32 {
  head.split(name).count() - 1
}

///|
/// The head of a serialized response, up to the blank line.
fn head_of(out : String) -> StringView {
  match out.find("\r\n\r\n") {
    Some(i) => out[:i]
    None => out
  }
}

///|
/// A stream that declared its length is framed by that length: the peer knows
/// when the body ends without a chunked coding, and the body is raw bytes.
async test "a sized stream is framed by Content-Length" {
  let app = @web.App::new()
  let app = app.get("/sized", _ => {
    @web.Response::stream(
      async fn(sink) {
        @web.BodySink::write(sink, b"hello")
        @web.BodySink::end(sink)
      },
      length=5L,
    )
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sized HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  let head = head_of(out)
  assert_eq(count_field(head, "Content-Length:"), 1)
  assert_true(head.contains("Content-Length: 5\r\n"), msg=head)
  // A length and a transfer coding are mutually exclusive framing.
  assert_false(head.contains("Transfer-Encoding"), msg=head)
  // The body is raw: no chunk header in front of it.
  assert_true(out.has_suffix("hello"), msg=out)
  assert_false(out.contains("5\r\nhello"), msg=out)
}

///|
/// HTTP/1.0 has no chunked coding, but a length is legal there too, so a
/// sized stream is still framed by `Content-Length`.
async test "a sized stream is framed by Content-Length over HTTP/1.0" {
  let app = @web.App::new()
  let app = app.get("/sized", _ => {
    @web.Response::stream(
      async fn(sink) {
        @web.BodySink::write(sink, b"hello")
        @web.BodySink::end(sink)
      },
      length=5L,
    )
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sized HTTP/1.0\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  let head = head_of(out)
  assert_eq(count_field(head, "Content-Length:"), 1)
  assert_true(head.contains("Content-Length: 5\r\n"), msg=head)
  assert_false(head.contains("Transfer-Encoding"), msg=head)
  assert_true(out.has_suffix("hello"), msg=out)
}

///|
/// A `HEAD` response describes the body a `GET` would return: the producer
/// must not run, and the head must still carry the length of that body.
async test "HEAD of a sized stream runs no producer and keeps its length" {
  let ran = @ref.Ref(0)
  let app = @web.App::new()
  let app = app.get("/sized", _ => {
    @web.Response::stream(
      async fn(sink) {
        ran.val = ran.val + 1
        @web.BodySink::write(sink, b"hello")
        @web.BodySink::end(sink)
      },
      length=5L,
    )
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"HEAD /sized HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_eq(ran.val, 0)
  let out = @utf8.decode_lossy(scripted.written())
  let head = head_of(out)
  assert_true(head.contains("Content-Length: 5\r\n"), msg=head)
  assert_false(out.contains("hello"), msg=out)
}

///|
/// The head promised `Content-Length: 5` and the body is four bytes. The
/// framing is broken, so the connection cannot carry another message: it is
/// closed, and the peer sees a truncated response.
async test "a short sized stream closes the connection" {
  let app = @web.App::new()
  let app = app.get("/sized", _ => {
    @web.Response::stream(
      async fn(sink) {
        @web.BodySink::write(sink, b"hell")
        @web.BodySink::end(sink)
      },
      length=5L,
    )
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sized HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(scripted.is_closed())
}

///|
/// A producer that fails leaves the response unfinished, so the connection
/// is closed. The producer here wrote every byte it promised and then failed:
/// the byte count alone would not show the failure.
async test "a throwing producer closes the h1 connection" {
  let app = @web.App::new()
  let app = app.get("/sized", _ => {
    @web.Response::stream(
      async fn(sink) {
        @web.BodySink::write(sink, b"hello")
        raise Failure("producer failed")
      },
      length=5L,
    )
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /sized HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(scripted.is_closed())
}

///|
/// A stream without a declared length stays chunked: the peer has no other way
/// to know when the body ends.
async test "unsized stream reports no length and stays chunked over h1" {
  let app = @web.App::new()
  let app = app.get("/s", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"plain")
      @web.BodySink::end(sink)
    })
  }) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"GET /s HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.written())
  let head = head_of(out)
  assert_true(head.contains("Transfer-Encoding: chunked\r\n"), msg=head)
  assert_eq(count_field(head, "Content-Length:"), 0)
}
