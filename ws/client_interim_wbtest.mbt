///|
async fn owned_opening_refusal(input : Bytes) -> ClientOpeningExchangeError {
  let transport = @server.ScriptedTransport::new(input)
  let mut dials = 0
  let result = try {
    let (session, _) = open_client_session(
      "localhost",
      80,
      "/books",
      1000,
      () => {
        dials += 1
        (transport, None)
      },
      compressed=false,
    )
    session.abort()
    None
  } catch {
    ClientSessionError::Opening(err) => Some(err)
    err => raise err
  }
  assert_eq(dials, 1)
  assert_true(transport.is_closed())
  let wire = transport.written()
  guard @http.parse_head(wire[:], limits=@http.default_limits)
    is Complete(request, used) else {
    fail("expected one opening request")
  }
  assert_eq(request.target(), "/books")
  assert_eq(used, wire.length())
  guard result is Some(err) else { fail("expected a refused upgrade") }
  err
}

///|
async test "informational opening: eight heads still reach the actual final status" {
  let hints = @utf8.encode("HTTP/1.1 103 Early Hints\r\n\r\n".repeat(8))
  let refusal = owned_opening_refusal(
    hints + b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n",
  )
  assert_true(refusal is Handshake(HttpStatus(200)))
}

///|
async test "informational opening: nine heads exceed the owned budget" {
  let hints = @utf8.encode("HTTP/1.1 103 Early Hints\r\n\r\n".repeat(9))
  assert_true(owned_opening_refusal(hints) is HeadLimit)
}

///|
async test "informational opening: caller-owned exchange still returns the first status" {
  let mut writes = 0
  let mut reads = 0
  let err = try {
    ignore(
      exchange_client_opening(
        authority="localhost",
        target="/books",
        timeout_ms=1000,
        write=_ => writes += 1,
        read=_ => {
          reads += 1
          Some(
            b"HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n",
          )
        },
      ),
    )
    None
  } catch {
    err => Some(err)
  }
  assert_true(err is Some(Handshake(HttpStatus(103))))
  assert_eq(writes, 1)
  assert_eq(reads, 1)
}

///|
async test "informational opening: final 101 still needs WebSocket validation" {
  let refusal = owned_opening_refusal(
    b"HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n\r\n",
  )
  assert_true(refusal is Handshake(MissingUpgrade))
}

///|
async test "informational opening: only HTTP/1.1 bodyless interim heads are skipped" {
  let version = owned_opening_refusal(b"HTTP/1.0 103 Early Hints\r\n\r\n")
  assert_true(version is Handshake(HttpVersion))
  let framing = owned_opening_refusal(
    b"HTTP/1.1 103 Early Hints\r\nContent-Length: 0\r\n\r\n",
  )
  assert_true(framing is Parse(Malformed(_)))
}

///|
async test "informational opening: split hint keeps the final head prefix" {
  let chunks = [
    b"HTTP/1.1 103 Early Hin", b"ts\r\n\r\nHTTP/1.1 20", b"0 OK\r\nContent-Length: 0\r\n\r\n",
  ]
  let mut reads = 0
  let err = try {
    ignore(
      receive_client_opening(
        "dGhlIHNhbXBsZSBub25jZQ==",
        _ => {
          guard reads < chunks.length() else { fail("one read too many") }
          let piece = chunks[reads]
          reads += 1
          Some(piece)
        },
        compressed=false,
        protocols=[],
        allow_interim=true,
      ),
    )
    None
  } catch {
    ClientOpeningExchangeError::_ as e => Some(e)
    e => raise e
  }
  assert_true(err is Some(Handshake(HttpStatus(200))))
  assert_eq(reads, 3)
}
