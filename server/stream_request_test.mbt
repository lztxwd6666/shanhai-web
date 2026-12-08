///|
/// Streaming request bodies: a route declared `streaming=true` never buffers its
/// body; it reads the payload incrementally and can stop early.
async test "a streaming route reads the body incrementally" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/upload",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("expected a stream").status(500)
      }
      let first = payload.read(max_len=4) catch {
        _ => return @web.Response::text("read").status(500)
      }
      let second = payload.read(max_len=4) catch {
        _ => return @web.Response::text("read").status(500)
      }
      match (first, second) {
        (Some(a), Some(b)) =>
          @web.Response::text(
            @utf8.decode_lossy(a) + "|" + @utf8.decode_lossy(b),
          )
        _ => @web.Response::text("short").status(500)
      }
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /upload HTTP/1.1\r\nHost: a\r\nContent-Length: 8\r\n\r\nabcdefgh",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.has_suffix("abcd|efgh"))
}

///|
async test "a buffered route still receives the whole body" {
  let app = @web.App::new()
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(
    @utf8.decode_lossy(scripted.output.to_bytes()).has_suffix("hello"),
  )
}

///|
async test "a streaming route with no body is handed an empty payload" {
  let app = @web.App::new()
  let app = app.get(
    "/s",
    req => {
      match req.body_stream() {
        Some(p) => @web.Response::text("stream " + p.is_exhausted().to_string())
        None => @web.Response::text("buffered")
      }
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(b"GET /s HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(
    @utf8.decode_lossy(scripted.output.to_bytes()).has_suffix("stream true"),
  )
}

///|
async test "a streaming route can copy the body without buffering it all" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/copy",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("no stream").status(500)
      }
      let body = payload.read_all(limit=1024) catch {
        _ => return @web.Response::text("too large").status(413)
      }
      @web.Response::bytes(body)
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /copy HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(
    @utf8.decode_lossy(scripted.output.to_bytes()).has_suffix("hello world"),
  )
}

///|
async test "a streaming route enforces the caller's limit" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/small",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("no stream").status(500)
      }
      let _ = payload.read_all(limit=4) catch {
        _ => return @web.Response::text("too large").status(413)
      }
      @web.Response::text("ok")
    },
    streaming=true,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /small HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(@utf8.decode_lossy(scripted.output.to_bytes()).contains("413"))
}

///|
async test "a route body cap rejects an oversized body" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  // RFC 9110 §15.5.4: a body over the cap is 413, not a generic 400.
  assert_true(out.contains("413"), msg=out)
  assert_false(out.contains("ok"))
}

///|
async test "a body within the route cap is accepted" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    req => @web.Response::bytes(req.body()),
    body_limit=64L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  assert_true(
    @utf8.decode_lossy(scripted.output.to_bytes()).has_suffix("hello"),
  )
}

///|
async test "a route body cap also bounds a chunked body" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    req => @web.Response::bytes(req.body()),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("413"), msg=out)
  assert_false(out.contains("hello"))
}

///|
async test "a streaming route's body cap bounds the payload" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => return @web.Response::text("no stream").status(500)
      }
      let got = payload.read_all(limit=1024) catch {
        _ => return @web.Response::text("too large").status(413)
      }
      @web.Response::bytes(got)
    },
    streaming=true,
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("413"), msg=out)
  assert_false(out.contains("hello world"))
}

///|
async test "Expect 100-continue is refused when the head already exceeds the cap" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/tiny",
    _ => @web.Response::text("ok"),
    body_limit=4L,
  ) catch {
    _ => fail("route")
  }
  let scripted = ScriptedTransport::new(
    b"POST /tiny HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 11\r\n\r\nhello world",
  )
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  // The server must not invite a body it has already decided to reject.
  assert_false(out.contains("100 Continue"), msg=out)
  assert_true(out.contains("413"), msg=out)
}

///|
/// A route may raise its cap above the 2 MiB server default. The driver must
/// pass the route's cap all the way to the read, not re-apply the default.
async test "a route body cap larger than the default is honored" {
  let app = @web.App::new()
  let app = app.route(
    @http.Method::Post,
    "/big",
    req => @web.Response::text(req.body().length().to_string()),
    body_limit=3L * 1024L * 1024L,
  ) catch {
    _ => fail("route")
  }
  let n = 2 * 1024 * 1024 + 1024 // just over the 2 MiB default
  let head = @utf8.encode(
    "POST /big HTTP/1.1\r\nHost: a\r\nContent-Length: \{n}\r\n\r\n",
  )
  let full = @buffer.Buffer()
  full.write_bytesview(head)
  full.write_bytesview(Bytes::from_array(FixedArray::make(n, b'x')))
  let scripted = ScriptedTransport::new(full.to_bytes())
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  serve_connection(app, conn, Config::new()) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(scripted.output.to_bytes())
  assert_true(out.contains("200"), msg=out)
  assert_true(out.contains(n.to_string()), msg=out)
}
