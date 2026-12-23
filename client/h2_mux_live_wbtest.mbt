///|
async fn mux_get(client : Client, url : String) -> Response raise ClientError {
  client.send(Request::new(verb="GET", url~))
}

///|
fn parse_part(text : String, name : String) -> Int32 {
  for part in text.split(" ") {
    if part.has_prefix(name + "=") {
      return @string.parse_int(part[name.length() + 1:].to_owned()) catch {
        _ => -1
      }
    }
  }
  -1
}

///|
async fn mux_text(client : Client, url : String) -> String raise ClientError {
  let response = client.send(Request::new(verb="GET", url~))
  @utf8.decode_lossy(response.body)
}

///|
async test "default client multiplexes verified HTTP/2 streams" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(_) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let url = match @env.get_env_var("SHANHAI_H2_MUX_COUNTERS_URL") {
    Some(url) => url
    None => fail("missing dedicated counter peer")
  }
  let client = Client::new()
    .tls_root(ca)
    .timeout_ms(10000)
    .max_body_bytes(4 * 1024 * 1024)
  defer client.close()
  // Concurrent streams: four requests, server limit two, same connection.
  let results : Array[String] = []
  @async.with_task_group(group => {
    for i in 1..<=4 {
      group.spawn_bg(() => {
        let response = client.send(
          Request::new(
            verb="GET",
            url=url + "/slow?id=" + i.to_string() + "&ms=120",
          ),
        )
        results.push(@utf8.decode_lossy(response.body))
      })
    }
  })
  assert_eq(results.length(), 4)
  let sessions = Map([])
  let streams = Map([])
  for line in results {
    let parts = line.split("|").collect()
    assert_eq(parts.length(), 3)
    sessions.set(parts[1], ())
    streams.set(parts[2], ())
  }
  assert_eq(sessions.length(), 1)
  assert_eq(streams.length(), 4)
  assert_eq(client.pool_size(), 1)
  let stats = mux_text(client, url + "/stats") catch { _ => fail("stats") }
  assert_true(stats.contains("sessions=1"), msg=stats)
  assert_eq(parse_part(stats, "max_active"), 2)
  // PING and a large response using receive-window updates.
  let pong = mux_get(client, url + "/ping") catch { _ => fail("ping") }
  assert_eq(pong.body, b"pong")
  let large = client.send(
    Request::new(verb="GET", url=url + "/large?size=200000"),
  ) catch {
    _ => fail("large")
  }
  assert_eq(large.body.length(), 200000)
  assert_eq(large.body[0], b'\x00')
  assert_eq(large.body[1000], (1000 % 251).to_byte())
  let small = client.max_body_bytes(100L)
  let too_large = try {
    ignore(mux_get(small, url + "/large?size=200000"))
    false
  } catch {
    ClientError::BodyTooLarge(100L) => true
    _ => false
  }
  assert_true(too_large)
  let after_large_error = mux_get(client, url + "/ok") catch {
    _ => fail("after body cap")
  }
  assert_eq(after_large_error.body, b"ok")
  // Upload larger than the peer's 4096-byte initial stream window.
  let upload = Bytes::from_array(
    FixedArray::make(32768, b'\x00').mapi((i, _) => (i % 251).to_byte()),
  )
  let posted = client.send(
    Request::new(verb="POST", url=url + "/echo-size")
    .header("Content-Type", "application/octet-stream")
    .body(upload),
  ) catch {
    _ => fail("upload")
  }
  assert_eq(@utf8.decode_lossy(posted.body), "32768|0|137")
  let calls : Array[Int32] = []
  let streamed = client.send_h2_upload(
    Request::new(verb="POST", url=url + "/echo-size").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    content_length=81920L,
    next_chunk=async fn() {
      @async.pause()
      let n = calls.length()
      if n >= 20 {
        return None
      }
      calls.push(n)
      Some(
        Bytes::from_array(
          FixedArray::make(4096, b'\x00').mapi((j, _) => {
            ((n * 4096 + j) % 251).to_byte()
          }),
        ),
      )
    },
  ) catch {
    _ => fail("streaming upload")
  }
  assert_eq(@utf8.decode_lossy(streamed.body), "81920|0|93")
  assert_eq(calls.length(), 20)
  assert_eq(client.pool_size(), 1)
  // RST_STREAM affects one stream; the connection stays usable.
  let reset_failed = try {
    ignore(mux_get(client, url + "/reset"))
    false
  } catch {
    ClientError::Io(_) => true
    _ => false
  }
  assert_true(reset_failed)
  let after_reset = mux_get(client, url + "/ok") catch {
    _ => fail("after reset")
  }
  assert_eq(after_reset.body, b"ok")
  // Timeout/cancel on one stream, then reuse.
  let short = client.timeout_ms(150)
  let timed_out = try {
    ignore(mux_get(short, url + "/wait"))
    false
  } catch {
    ClientError::Timeout => true
    _ => false
  }
  assert_true(timed_out)
  let upload_timeout = try {
    ignore(
      short.send_h2_upload(
        Request::new(verb="POST", url=url + "/echo-size"),
        content_type="text/plain",
        next_chunk=async fn() {
          // A stalled chunk producer: the 500 ms pause outlives the 150 ms
          // client deadline with a wide margin.
          @async.sleep(500)
          Some(b"late")
        },
      ),
    )
    false
  } catch {
    ClientError::Timeout => true
    _ => false
  }
  assert_true(upload_timeout)
  // Poll the peer's stats until the cancelled upload stops counting as active
  // instead of guessing how long cleanup takes with a fixed sleep.
  let mut active = -1
  for _ in 0..<100 {
    let stats = mux_text(client, url + "/stats") catch {
      _ => fail("after cancel stats")
    }
    active = parse_part(stats, "active")
    if active == 0 {
      break
    }
    @async.sleep(10)
  }
  assert_eq(active, 0)
  let after_timeout = mux_get(client, url + "/ok") catch {
    _ => fail("after timeout")
  }
  assert_eq(after_timeout.body, b"ok")
  // Server disconnect: idempotent GET retries once on a fresh connection.
  let dropped_get = mux_get(client, url + "/drop-once") catch {
    _ => fail("drop-once")
  }
  assert_eq(dropped_get.body, b"recovered")
  let after_get = mux_get(client, url + "/ok") catch { _ => fail("after drop") }
  assert_eq(after_get.body, b"ok")
  // Non-idempotent POST is never retried after the disconnect.
  let post_failed = try {
    ignore(
      client.send(
        Request::new(verb="POST", url=url + "/drop-post")
        .header("Content-Type", "text/plain")
        .body(b"once"),
      ),
    )
    false
  } catch {
    ClientError::Io(_) => true
    _ => false
  }
  assert_true(post_failed)
  let after_post_drop = mux_get(client, url + "/ok") catch {
    _ => fail("after post drop")
  }
  assert_eq(after_post_drop.body, b"ok")
  let final_stats = mux_text(client, url + "/stats") catch {
    _ => fail("final stats")
  }
  assert_eq(parse_part(final_stats, "drop_post"), 1)
  // GOAWAY drains the old connection; a fresh one serves the next request.
  let before_goaway = parse_part(final_stats, "sessions")
  let bye = mux_get(client, url + "/goaway") catch { _ => fail("goaway") }
  assert_eq(bye.body, b"bye")
  // The peer sent GOAWAY before the response bytes, so the next request
  // deterministically opens a fresh connection.
  let after_goaway = mux_get(client, url + "/ok") catch {
    _ => fail("after goaway")
  }
  assert_eq(after_goaway.body, b"ok")
  let goaway_stats = mux_text(client, url + "/stats") catch {
    _ => fail("goaway stats")
  }
  assert_true(parse_part(goaway_stats, "sessions") > before_goaway)
  let cookie_body = mux_text(client, url + "/set-cookie") catch {
    _ => fail("set-cookie")
  }
  assert_eq(cookie_body, "cookie")
  assert_eq(client.cookie_header("localhost", "https"), Some("a=b"))
  client.close()
  assert_eq(client.pool_size(), 0)
  let upload_client = Client::new().tls_root(ca).timeout_ms(10000)
  defer upload_client.close()
  let chunks = Ref(0)
  let uploaded = upload_client.send_h2_upload(
    Request::new(verb="POST", url=url + "/cookie-upload"),
    content_type="text/plain",
    next_chunk=async fn() {
      @async.pause()
      if chunks.val == 0 {
        chunks.val = 1
        Some(b"hi")
      } else {
        None
      }
    },
  ) catch {
    _ => fail("cookie upload")
  }
  assert_eq(@utf8.decode_lossy(uploaded.body), "2")
  assert_eq(upload_client.cookie_header("localhost", "https"), Some("up=1"))
}

///|
async test "default client HEAD preserves representation length on verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let address = url + "/head-catalog"
  let head = client.send(Request::new(verb="HEAD", url=address))
  assert_eq(head.status, 200)
  assert_eq(head.header("content-length"), Some("5"))
  assert_eq(head.body, b"")
  let get = mux_get(client, address)
  assert_eq(get.status, 200)
  assert_eq(get.header("content-length"), Some("5"))
  assert_eq(get.body, b"books")
  guard head.header("x-fixture-session") is Some(session) else {
    fail("HEAD did not reach the HTTP/2 fixture")
  }
  assert_eq(get.header("x-fixture-session"), Some(session))
  assert_eq(head.header("x-fixture-stream"), Some("1"))
  assert_eq(get.header("x-fixture-stream"), Some("3"))
}

///|
async test "early upload: final 413 wakes a parked producer without closing its sibling" {
  guard @env.get_env_var("SHANHAI_H2_MUX_EARLY_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  check_early_upload(url, ca, sibling=true)
}

///|
async test "early upload: final 413 arrives without a sibling reader" {
  guard @env.get_env_var("SHANHAI_H2_MUX_SOLO_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  check_early_upload(url, ca, sibling=false)
}

///|
async fn check_early_upload(url : String, ca : String, sibling~ : Bool) -> Unit {
  let client = Client::new().tls_root(ca).timeout_ms(2500)
  defer client.close()
  let release_client = if sibling {
    client
  } else {
    Client::new().tls_root(ca).timeout_ms(2500)
  }
  defer (if !sibling { release_client.close() })
  let started : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  let park : @async.Queue[Bytes?] = @async.Queue(kind=Blocking(1))
  let mut pulls = 0
  let mut cleaned = 0
  let mut session = ""
  @async.with_task_group(group => {
    let upload = group.spawn(no_wait=true, () => {
      Ok(
        client.send_h2_upload(
          Request::new(verb="POST", url=url + "/early-upload"),
          content_type="application/octet-stream",
          content_length=2048L,
          next_chunk=() => {
            pulls += 1
            if pulls == 1 {
              Some(Bytes::make(1024, b'u'))
            } else {
              defer {
                cleaned += 1
              }
              started.put(())
              park.get()
            }
          },
        ),
      ) catch {
        err => Err(err)
      }
    })
    defer upload.cancel()
    started.get()
    let release = mux_get(release_client, url + "/early-sibling") catch {
      _ => fail("sibling GET did not complete")
    }
    assert_eq(release.status, 200)
    session = @utf8.decode_lossy(release.body)
    let before = mux_text(release_client, url + "/early-stats")
    let parts = before.split("|").collect()
    assert_eq(parts.length(), 3)
    assert_eq(parts[1], "1024")
    assert_eq(parts[2], session)
    assert_eq(parts[0] == session, sibling)
    // For the non-sibling case, no task reads on the upload connection
    // before the upload call returns.
    session = parts[0].to_owned()
    guard upload.wait() is Ok(rejected) else {
      fail("release request returned 200 but upload did not return 413")
    }
    assert_eq(rejected.status, 413)
    assert_eq(rejected.body, b"upload too large")
  })
  assert_eq(pulls, 2)
  assert_eq(cleaned, 1)
  assert_eq(
    mux_text(client, url + "/early-closed"),
    session + "|1024|8|" + session + "|1",
  )
}

///|
async test "known empty upload ends at zero HTTP/2 stream credit" {
  guard @env.get_env_var("SHANHAI_H2_MUX_ZERO_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(3000)
  defer client.close()
  let calls = Ref(0)
  let response = client.send_h2_upload(
    Request::new(verb="POST", url=url + "/empty-upload"),
    content_type="text/plain",
    content_length=0L,
    next_chunk=async fn() {
      @async.pause()
      calls.val += 1
      None
    },
  )
  assert_eq(response.status, 201)
  assert_eq(response.body, b"received empty upload")
  assert_eq(calls.val, 1)
}

///|
async test "HTTPS HTTP/1.1 fallback retains the negotiated connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(_) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let url = match @env.get_env_var("SHANHAI_HTTPS_H1_COUNTERS_URL") {
    Some(url) => url
    None => fail("missing dedicated counter peer")
  }
  let client = Client::new().tls_root(ca).timeout_ms(10000)
  defer client.close()
  for count in 1..<=2 {
    let response = mux_get(client, url + "/books")
    assert_eq(response.status, 200)
    assert_eq(response.body, b"books")
    assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
    assert_eq(response.header("x-loopback-requests"), Some(count.to_string()))
    assert_eq(response.header("x-loopback-handshakes"), Some("1"))
  }
  let checked = client.send(
    Request::new(verb="GET", url=url + "/books").header(
      "If-None-Match", "\"books-v1\"",
    ),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.header("etag"), Some("\"books-v1\""))
  assert_eq(checked.header("content-length"), Some("5"))
  assert_eq(checked.body, b"")
  assert_eq(checked.header("x-loopback-alpn"), Some("http/1.1"))
  assert_eq(checked.header("x-loopback-requests"), Some("3"))
  assert_eq(checked.header("x-loopback-handshakes"), Some("1"))
}

///|
async test "HTTPS without ALPN reuses the verified HTTP/1.1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_NO_ALPN_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(10000)
  defer client.close()
  let first = mux_get(client, url + "/books")
  let second = mux_get(client, url + "/books")
  for response in [first, second] {
    assert_eq(response.status, 200)
    assert_eq(response.body, b"books")
    assert_eq(response.header("x-loopback-alpn"), Some("none"))
    assert_eq(response.header("x-loopback-handshakes"), Some("1"))
  }
  assert_eq(first.header("x-loopback-requests"), Some("1"))
  assert_eq(second.header("x-loopback-requests"), Some("2"))
  guard first.header("x-loopback-connection") is Some(connection) else {
    fail("expected the peer's connection identity")
  }
  assert_eq(second.header("x-loopback-connection"), Some(connection))
}

///|
async test "default client keeps HTTP/2 response sections separate" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let response = mux_get(client, url + "/sections")
  assert_eq(response.status, 200)
  assert_eq(response.body, b"books")
  assert_eq(response.header("content-length"), Some("5"))
  assert_eq(response.header("link"), None)
  assert_eq(response.header("x-edition"), Some("published"))
  assert_eq(response.headers.filter(field => field.0 == "x-edition"), [
    ("x-edition", "published"),
  ])
  guard response.header("x-fixture-session") is Some(session) else {
    fail("GET did not reach the HTTP/2 fixture")
  }
  let next = mux_get(client, url + "/sections-completed")
  assert_eq(next.status, 200)
  assert_eq(next.body, b"trailers sent")
  assert_eq(next.header("x-fixture-session"), Some(session))
  assert_eq(response.header("x-fixture-stream"), Some("1"))
  assert_eq(next.header("x-fixture-stream"), Some("3"))
}

///|
async fn verify_conditional_head(
  client : Client,
  url : String,
  method_header : String,
) -> Response {
  let tag = "\"books-v1\""
  let checked = client.send(
    Request::new(verb="HEAD", url~).header("If-None-Match", tag),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.header("etag"), Some(tag))
  assert_eq(checked.header("content-length"), Some("5"))
  assert_eq(checked.header(method_header), Some("HEAD"))
  assert_eq(checked.body, b"")
  checked
}

///|
async test "default conditional HEAD reuses verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let url = origin + "/conditional-catalog"
  let checked = verify_conditional_head(client, url, "x-fixture-method")
  let next = mux_get(client, url)
  guard checked.header("x-fixture-session") is Some(session) else {
    fail("expected the peer's session identity")
  }
  assert_eq(next.status, 200)
  assert_eq(next.body, b"books")
  assert_eq(next.header("x-fixture-session"), Some(session))
  assert_eq(checked.header("x-fixture-stream"), Some("1"))
  assert_eq(next.header("x-fixture-stream"), Some("3"))
}

///|
async test "default conditional HEAD reaches sequential verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let checked = verify_conditional_head(
    client,
    origin + "/conditional-catalog",
    "x-fixture-method",
  )
  assert_eq(checked.header("x-fixture-stream"), Some("1"))
}

///|
async test "default conditional HEAD reuses negotiated HTTPS HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_CONDITIONAL_HEAD_URL")
    is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let url = origin + "/books"
  let checked = verify_conditional_head(client, url, "x-loopback-method")
  let next = mux_get(client, url)
  assert_eq(checked.header("x-loopback-alpn"), Some("http/1.1"))
  assert_eq(next.status, 200)
  assert_eq(next.body, b"books")
  guard checked.header("x-loopback-connection") is Some(connection) else {
    fail("expected the peer's connection identity")
  }
  assert_eq(next.header("x-loopback-connection"), Some(connection))
}

///|
async fn verify_date_revalidation(
  client : Client,
  origin : String,
) -> (Response, Response) {
  let url = origin + "/dated-catalog"
  let initial = mux_get(client, url)
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"books")
  assert_eq(initial.header("etag"), None)
  guard initial.header("last-modified") is Some(date) else {
    fail("expected a date-only validator")
  }
  let checked = client.send(
    Request::new(verb="GET", url~).header("If-Modified-Since", date),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.body, b"")
  assert_eq(checked.header("last-modified"), Some(date))
  (initial, checked)
}

///|
async test "default date revalidation reuses verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (first, checked) = verify_date_revalidation(client, origin)
  guard first.header("x-fixture-session") is Some(session) else {
    fail("expected a negotiated HTTP/2 session")
  }
  assert_eq(checked.header("x-fixture-session"), Some(session))
  assert_eq(first.header("x-fixture-stream"), Some("1"))
  assert_eq(checked.header("x-fixture-stream"), Some("3"))
}

///|
async test "default date revalidation reaches sequential verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let (first, checked) = verify_date_revalidation(client, origin)
  guard first.header("x-fixture-session") is Some(session) &&
    checked.header("x-fixture-session") is Some(next) else {
    fail("expected verified HTTP/2 on both requests")
  }
  assert_true(session != next)
  assert_eq(checked.header("x-fixture-stream"), Some("1"))
}

///|
async test "default date revalidation reuses negotiated HTTPS HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (first, checked) = verify_date_revalidation(client, origin)
  assert_eq(checked.header("x-loopback-alpn"), Some("http/1.1"))
  guard first.header("x-loopback-connection") is Some(connection) else {
    fail("expected a negotiated HTTP/1.1 connection")
  }
  assert_eq(checked.header("x-loopback-connection"), Some(connection))
}

///|
async fn verify_date_head(
  client : Client,
  origin : String,
  method_field : String,
) -> (Response, Response) {
  let head = Request::new(verb="HEAD", url=origin + "/dated-catalog")
  let modified = "Tue, 15 Dec 2026 10:00:00 GMT"
  let current = client.send(head.header("If-Modified-Since", modified))
  let older = client.send(
    head.header("If-Modified-Since", "Mon, 14 Dec 2026 10:00:00 GMT"),
  )
  assert_eq(current.status, 304)
  assert_eq(current.header("x-date-case"), Some("current"))
  assert_eq(older.status, 200)
  assert_eq(older.header("x-date-case"), Some("older"))
  for response in [current, older] {
    assert_eq(response.body, b"")
    assert_eq(response.header("last-modified"), Some(modified))
    assert_eq(response.header("content-length"), Some("5"))
    assert_eq(response.header(method_field), Some("HEAD"))
  }
  (current, older)
}

///|
async test "default dated HEAD reuses verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (current, older) = verify_date_head(client, origin, "x-fixture-method")
  guard current.header("x-fixture-session") is Some(session) else {
    fail("expected a negotiated HTTP/2 session")
  }
  assert_eq(older.header("x-fixture-session"), Some(session))
  assert_eq(current.header("x-fixture-stream"), Some("1"))
  assert_eq(older.header("x-fixture-stream"), Some("3"))
}

///|
async test "default dated HEAD reaches sequential verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let (current, older) = verify_date_head(client, origin, "x-fixture-method")
  guard current.header("x-fixture-session") is Some(session) &&
    older.header("x-fixture-session") is Some(next) else {
    fail("expected two verified HTTP/2 sessions")
  }
  assert_true(session != next)
  assert_eq(older.header("x-fixture-stream"), Some("1"))
}

///|
async test "default dated HEAD reuses negotiated HTTPS HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (current, older) = verify_date_head(client, origin, "x-loopback-method")
  assert_eq(current.header("x-loopback-alpn"), Some("http/1.1"))
  guard current.header("x-loopback-connection") is Some(connection) else {
    fail("expected a negotiated HTTP/1.1 connection")
  }
  assert_eq(older.header("x-loopback-connection"), Some(connection))
}

///|
async test "default conditional GET reuses verified HTTP/2 after a bodyless 304" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let url = url + "/conditional-catalog"
  let first = mux_get(client, url)
  assert_eq(first.status, 200)
  assert_eq(first.body, b"books")
  guard first.header("etag") is Some(tag) &&
    first.header("x-fixture-session") is Some(session) else {
    fail("expected a versioned representation from the HTTP/2 peer")
  }
  let checked = client.send(
    Request::new(verb="GET", url~)
    .header("If-None-Match", tag)
    .header("Accept", "text/plain"),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.header("etag"), Some(tag))
  assert_eq(checked.header("content-length"), Some("5"))
  assert_eq(checked.body, b"")
  let next = mux_get(client, url)
  assert_eq(next.status, 200)
  assert_eq(next.body, b"books")
  assert_eq(checked.header("x-fixture-session"), Some(session))
  assert_eq(next.header("x-fixture-session"), Some(session))
  assert_eq(first.header("x-fixture-stream"), Some("1"))
  assert_eq(checked.header("x-fixture-stream"), Some("3"))
  assert_eq(next.header("x-fixture-stream"), Some("5"))
}

///|
async test "default conditional GET reaches sequential verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let checked = client.send(
    Request::new(verb="GET", url=url + "/conditional-catalog").header(
      "If-None-Match", "\"books-v1\"",
    ),
  )
  assert_eq(checked.status, 304)
  assert_eq(checked.header("etag"), Some("\"books-v1\""))
  assert_eq(checked.header("content-length"), Some("5"))
  assert_eq(checked.body, b"")
  assert_eq(checked.header("x-fixture-stream"), Some("1"))
}

///|
async test "default HTTPS 303 with zero Content-Length turns POST into a bodyless HTTP/2 GET" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  let response = client.send(
    Request::new(verb="POST", url=url + "/create-receipt")
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{\"title\":\"Oak\"}"),
  )
  assert_eq(response.status, 200)
  assert_eq(response.url, url + "/receipts/7")
  assert_eq(response.body, b"receipt 7: one POST, one GET")
  assert_eq(response.header("x-original-stream"), Some("1"))
  assert_eq(response.header("x-fixture-stream"), Some("3"))
  println("HTTP/2 303 Content-Length: 0: one POST, one GET, same session")
}

///|
async test "default HTTPS 307 preserves the buffered POST over HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  let response = client.send(
    Request::new(verb="POST", url=url + "/submit-draft")
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{\"title\":\"Maple\"}"),
  )
  assert_eq(response.status, 201)
  assert_eq(response.url, url + "/drafts/42")
  assert_eq(response.body, b"draft 42: exact POST on both streams")
  assert_eq(response.header("x-original-stream"), Some("1"))
  assert_eq(response.header("x-fixture-stream"), Some("3"))
}

///|
async test "default HTTP/2 POST receives bodyless 204 and reuses the session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  let saved = client.send(
    Request::new(verb="POST", url=url + "/save-oak")
    .header("Content-Type", "application/json")
    .body(b"{\"title\":\"Oak\"}"),
  )
  assert_eq(saved.status, 204)
  assert_eq(saved.header("content-length"), None)
  assert_eq(saved.body, b"")
  let receipt = client.send(Request::new(verb="GET", url=url + "/saved-oak"))
  assert_eq(receipt.status, 200)
  assert_eq(receipt.body, b"Oak saved once on this HTTP/2 session")
}

///|
async test "default HTTP/2 GET follows a query-only 302 on the same session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  let calendar = url + "/redirect-calendar"
  let response = client.send(
    Request::new(verb="GET", url=calendar + "?edition=old").header(
      "Accept", "text/plain",
    ),
  )
  assert_eq(response.status, 200)
  assert_eq(response.url, calendar + "?edition=new&time=09:30&label=oak%20desk")
  assert_eq(
    response.body,
    b"updated calendar: verified query on the same session",
  )
}

///|
async fn discover_catalog(client : Client, origin : String) -> Response {
  let result = client.send(
    Request::new(verb="OPTIONS", url=origin + "/capabilities"),
  )
  assert_eq(result.status, 204)
  assert_eq(result.body, b"")
  assert_eq(result.header("allow"), Some("GET, HEAD, OPTIONS"))
  result
}

///|
async test "default OPTIONS discovery reaches both verified HTTP/2 paths" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let options = discover_catalog(client, origin)
    assert_eq(options.header("x-fixture-stream"), Some("1"))
    let next = mux_get(client, origin + "/range-catalog")
    assert_eq(next.body, b"0123456789")
    if idle > 0 {
      assert_true(options.header("x-fixture-session") is Some(_))
      assert_eq(
        next.header("x-fixture-session"),
        options.header("x-fixture-session"),
      )
      assert_eq(next.header("x-fixture-stream"), Some("3"))
    } else {
      assert_eq(next.header("x-fixture-stream"), Some("1"))
    }
  }
}

///|
async test "default OPTIONS discovery retains negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let options = discover_catalog(client, origin)
  assert_eq(options.header("x-loopback-alpn"), Some("http/1.1"))
  assert_true(options.header("x-loopback-connection") is Some(_))
  let next = mux_get(client, origin + "/books")
  assert_eq(next.body, b"books")
  assert_eq(
    next.header("x-loopback-connection"),
    options.header("x-loopback-connection"),
  )
}

///|
async fn localized_catalog(client : Client, origin : String) -> Response {
  let response = client.send(
    Request::new(verb="GET", url=origin + "/localized-catalog")
    .header("Accept-Language", "fr-CA")
    .header("Accept", "text/plain"),
  )
  assert_eq(response.status, 200)
  assert_eq(response.body, b"Livres")
  assert_eq(response.header("content-language"), Some("fr-CA"))
  assert_eq(response.header("vary"), Some("Accept-Language"))
  response
}

///|
async test "default localized GET reaches both verified HTTP/2 paths" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let first = mux_get(client, origin + "/range-catalog")
    let response = localized_catalog(client, origin)
    if idle > 0 {
      assert_true(response.header("x-fixture-session") is Some(_))
      assert_eq(
        response.header("x-fixture-session"),
        first.header("x-fixture-session"),
      )
      assert_eq(response.header("x-fixture-stream"), Some("3"))
    } else {
      assert_eq(response.header("x-fixture-stream"), Some("1"))
    }
  }
}

///|
async test "default localized GET retains the negotiated HTTP/1.1 lease" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let first = mux_get(client, origin + "/books")
  let response = localized_catalog(client, origin)
  assert_eq(response.header("x-loopback-alpn"), Some("http/1.1"))
  assert_true(response.header("x-loopback-connection") is Some(_))
  assert_eq(
    response.header("x-loopback-connection"),
    first.header("x-loopback-connection"),
  )
}

///|
async fn revalidate_localized_catalog(
  client : Client,
  origin : String,
) -> (Response, Response) {
  let first = localized_catalog(client, origin)
  let tag = first.header("etag").unwrap()
  let next = client.send(
    Request::new(verb="GET", url=origin + "/localized-catalog")
    .header("If-None-Match", tag)
    .header("Accept-Language", "fr-CA")
    .header("Accept", "text/plain"),
  )
  assert_eq(next.status, 304)
  assert_eq(next.body, b"")
  assert_eq(next.header("etag"), Some(tag))
  assert_eq(next.header("vary"), Some("Accept-Language"))
  (first, next)
}

///|
async test "default localized revalidation reaches both verified HTTP/2 paths" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let (first, next) = revalidate_localized_catalog(client, origin)
    assert_true(next.header("x-fixture-session") is Some(_))
    if idle > 0 {
      assert_eq(
        next.header("x-fixture-session"),
        first.header("x-fixture-session"),
      )
      assert_eq(next.header("x-fixture-stream"), Some("3"))
    } else {
      assert_eq(next.header("x-fixture-stream"), Some("1"))
    }
  }
}

///|
async test "default localized revalidation retains the negotiated HTTP/1.1 lease" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (first, next) = revalidate_localized_catalog(client, origin)
  assert_eq(next.header("x-loopback-alpn"), Some("http/1.1"))
  assert_true(next.header("x-loopback-connection") is Some(_))
  assert_eq(
    next.header("x-loopback-connection"),
    first.header("x-loopback-connection"),
  )
}

///|
async test "default range GET reaches both verified HTTP/2 paths" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let url = origin + "/range-catalog"
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let full = mux_get(client, url)
    assert_eq(full.status, 200)
    assert_eq(full.body, b"0123456789")
    let partial = client.send(
      Request::new(verb="GET", url~)
      .header("Range", "bytes=2-4")
      .header("Accept", "application/octet-stream"),
    )
    assert_eq(partial.status, 206)
    assert_eq(partial.header("content-range"), Some("bytes 2-4/10"))
    assert_eq(partial.body, b"234")
    if idle > 0 {
      assert_true(full.header("x-fixture-session") is Some(_))
      assert_eq(
        partial.header("x-fixture-session"),
        full.header("x-fixture-session"),
      )
      assert_eq(partial.header("x-fixture-stream"), Some("3"))
    } else {
      assert_eq(partial.header("x-fixture-stream"), Some("1"))
    }
    let open_ended = client.send(
      Request::new(verb="GET", url~).header("Range", "bytes=4-"),
    )
    assert_eq(open_ended.status, 206)
    assert_eq(open_ended.header("content-range"), Some("bytes 4-9/10"))
    assert_eq(open_ended.body, b"456789")
    if idle > 0 {
      assert_eq(
        open_ended.header("x-fixture-session"),
        full.header("x-fixture-session"),
      )
      assert_eq(open_ended.header("x-fixture-stream"), Some("5"))
    } else {
      assert_eq(open_ended.header("x-fixture-stream"), Some("1"))
    }
    let whole = client.send(
      Request::new(verb="GET", url=url + "-full").header("Range", "bytes=2-4"),
    )
    assert_eq(whole.status, 200)
    assert_eq(whole.body, b"0123456789")
    assert_eq(whole.header("content-range"), None)
  }
}

///|
async test "default range GET retains the negotiated HTTP/1.1 lease" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let url = origin + "/range-catalog"
  let partial = client.send(
    Request::new(verb="GET", url~).header("Range", "bytes=2-4"),
  )
  assert_eq(partial.status, 206)
  assert_eq(partial.header("content-range"), Some("bytes 2-4/10"))
  assert_eq(partial.body, b"234")
  assert_eq(partial.header("x-loopback-alpn"), Some("http/1.1"))
  let open_ended = client.send(
    Request::new(verb="GET", url~).header("Range", "bytes=4-"),
  )
  assert_eq(open_ended.status, 206)
  assert_eq(open_ended.header("content-range"), Some("bytes 4-9/10"))
  assert_eq(open_ended.body, b"456789")
  assert_eq(open_ended.header("x-loopback-alpn"), Some("http/1.1"))
  assert_eq(
    open_ended.header("x-loopback-connection"),
    partial.header("x-loopback-connection"),
  )
  let full = mux_get(client, url)
  assert_eq(full.status, 200)
  assert_eq(full.body, b"0123456789")
  assert_true(partial.header("x-loopback-connection") is Some(_))
  assert_eq(
    full.header("x-loopback-connection"),
    partial.header("x-loopback-connection"),
  )
}

///|
async test "HTTPS HTTP/1.1 fallback decodes a chunked body before reuse" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_CHUNKED_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let chunked = mux_get(client, origin + "/chunked-catalog")
  assert_eq(chunked.status, 200)
  assert_eq(chunked.body, b"books")
  assert_eq(chunked.header("transfer-encoding"), Some("chunked"))
  assert_eq(chunked.header("content-length"), None)
  assert_eq(chunked.header("x-loopback-alpn"), Some("http/1.1"))
  guard chunked.header("x-loopback-connection") is Some(connection) &&
    !connection.is_empty() else {
    fail("missing connection marker from the HTTPS peer")
  }
  let next = mux_get(client, origin + "/books")
  assert_eq(next.status, 200)
  assert_eq(next.body, b"books")
  assert_eq(next.header("content-length"), Some("5"))
  assert_eq(next.header("x-loopback-handshakes"), Some("1"))
  assert_eq(next.header("x-loopback-connection"), Some(connection))
}

///|
async fn resume_catalog(
  client : Client,
  origin : String,
) -> (Response, Response) {
  let url = origin + "/resume-catalog"
  let partial = client.send(
    Request::new(verb="GET", url~)
    .header("Range", "bytes=4-")
    .header("If-Range", "\"current\""),
  )
  assert_eq(partial.status, 206)
  assert_eq(partial.header("content-range"), Some("bytes 4-9/10"))
  assert_eq(partial.header("etag"), Some("\"current\""))
  assert_eq(partial.body, b"456789")
  let whole = client.send(
    Request::new(verb="GET", url~)
    .header("If-Range", "\"older\"")
    .header("Range", "bytes=4-"),
  )
  assert_eq(whole.status, 200)
  assert_eq(whole.header("content-range"), None)
  assert_eq(whole.header("etag"), Some("\"current\""))
  assert_eq(whole.body, b"0123456789")
  (partial, whole)
}

///|
async test "default range GET resumes with strong tag on both HTTP/2 paths" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let (partial, whole) = resume_catalog(client, origin)
    assert_eq(partial.header("x-fixture-stream"), Some("1"))
    assert_true(partial.header("x-fixture-session") is Some(_))
    if idle > 0 {
      assert_eq(whole.header("x-fixture-stream"), Some("3"))
      assert_eq(
        whole.header("x-fixture-session"),
        partial.header("x-fixture-session"),
      )
    } else {
      assert_eq(whole.header("x-fixture-stream"), Some("1"))
    }
  }
}

///|
async test "default range GET resumes with strong tag over negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let (partial, whole) = resume_catalog(client, origin)
  assert_eq(partial.header("x-loopback-alpn"), Some("http/1.1"))
  assert_eq(whole.header("x-loopback-alpn"), Some("http/1.1"))
  assert_true(partial.header("x-loopback-connection") is Some(_))
  assert_eq(
    whole.header("x-loopback-connection"),
    partial.header("x-loopback-connection"),
  )
}

///|
async fn start_empty_export(client : Client, origin : String) -> Response {
  let url = origin + "/exports/7/start"
  let result = client.send(
    Request::new(verb="POST", url~).header("Accept", "text/plain"),
  )
  assert_eq(result.status, 202)
  assert_eq(result.body, b"export 7 queued")
  assert_eq(result.url, url)
  result
}

///|
async test "default empty POST reaches pooled and sequential HTTP/2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for idle in [2, 0] {
    let client = {
      ..Client::new().tls_root(ca).timeout_ms(5000),
      max_idle_per_host: idle,
    }
    defer client.close()
    let result = start_empty_export(client, origin)
    assert_eq(result.header("x-fixture-stream"), Some("1"))
    assert_true(result.header("x-fixture-session") is Some(_))
    if idle > 0 {
      let follow = mux_get(client, origin + "/range-catalog")
      assert_eq(follow.status, 200)
      assert_eq(
        follow.header("x-fixture-session"),
        result.header("x-fixture-session"),
      )
      assert_eq(follow.header("x-fixture-stream"), Some("3"))
    }
  }
}

///|
async test "default empty POST reaches negotiated HTTP/1.1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let result = start_empty_export(client, origin)
  assert_eq(result.header("x-loopback-alpn"), Some("http/1.1"))
  let follow = mux_get(client, origin + "/range-catalog")
  assert_eq(follow.status, 200)
  assert_eq(
    follow.header("x-loopback-connection"),
    result.header("x-loopback-connection"),
  )
}

///|
async test "default HTTPS close through an option clears both shared negotiated pools" {
  guard @env.get_env_var("SHANHAI_H2_MUX_HEAD_URL") is Some(h2) &&
    @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let base = Client::new().tls_root(ca)
  defer base.close()
  let timeout = base.timeout_ms(5000)
  let bounded = base.max_body_bytes(128L)
  for
    (url, identity) in [
      (h2 + "/head-catalog", "x-fixture-session"),
      (h1 + "/books", "x-loopback-connection"),
    ] {
    let first = mux_get(timeout, url)
    let reused = mux_get(bounded, url)
    assert_true(first.header(identity) is Some(_))
    assert_eq(reused.header(identity), first.header(identity))
    for response in [first, reused] {
      assert_eq(response.status, 200)
      assert_eq(response.body, b"books")
    }
    if url.has_suffix("/head-catalog") {
      assert_eq(first.header("x-fixture-stream"), Some("1"))
      assert_eq(reused.header("x-fixture-stream"), Some("3"))
    } else {
      assert_eq(first.header("x-loopback-alpn"), Some("http/1.1"))
      assert_eq(reused.header("x-loopback-alpn"), Some("http/1.1"))
    }
  }
  assert_eq(base.pool_size(), 2)
  // Retain both peer-generated identities across the explicit client close.
  let h2_before = mux_get(base, h2 + "/head-catalog")
  let h1_before = mux_get(base, h1 + "/books")
  timeout.close()
  for variant in [base, timeout, bounded] {
    assert_eq(variant.pool_size(), 0)
  }
  let h2_after = mux_get(bounded, h2 + "/head-catalog")
  let h1_after = mux_get(base, h1 + "/books")
  for
    (previous, current, key) in [
      (h2_before, h2_after, "x-fixture-session"),
      (h1_before, h1_after, "x-loopback-connection"),
    ] {
    assert_true(previous.header(key) is Some(_))
    assert_true(current.header(key) is Some(_))
    assert_true(current.header(key) != previous.header(key))
    assert_eq(current.status, 200)
    assert_eq(current.body, b"books")
  }
  assert_eq(h2_after.header("x-fixture-stream"), Some("1"))
  assert_eq(h1_after.header("x-loopback-alpn"), Some("http/1.1"))
  assert_eq(bounded.pool_size(), 2)
  println(
    "verified shared HTTPS option close and fresh HTTP/1.1 and HTTP/2 connections",
  )
}

///|
async test "default client clears a theme cookie on Max-Age zero" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2) &&
    @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for url in [h2, h1] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    let set = mux_get(client, url + "/theme-preference")
    assert_eq(set.status, 200)
    assert_eq(set.body, b"preference saved")
    let cleared = mux_get(client, url + "/theme-reset")
    assert_eq(cleared.status, 200)
    assert_eq(cleared.body, b"reset")
    let defaults = mux_get(client, url + "/theme-default")
    assert_eq(defaults.status, 200)
    assert_eq(defaults.body, b"default catalog")
    let marker = if url == h2 {
      "x-fixture-session"
    } else {
      "x-loopback-connection"
    }
    guard set.header(marker) is Some(session) else {
      fail("missing fixture session")
    }
    assert_eq(cleared.header(marker), Some(session))
    assert_eq(defaults.header(marker), Some(session))
  }
}

///|
async test "closing client prevents in-flight HTTP1 response from refilling pool" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(plain) &&
    @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(secure) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for url in [plain, secure] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    let control = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    defer control.close()
    @async.with_task_group(group => {
      let active = group.spawn(() => mux_get(client, url + "/pool-held"))
      let ready = mux_get(control, url + "/pool-ready")
      assert_eq(ready.body, b"request received")
      client.close()
      let released = mux_get(control, url + "/pool-release")
      assert_eq(released.body, b"released")
      let completed = active.wait()
      assert_eq(completed.status, 200)
      assert_eq(completed.body, b"completed before reuse")
      let next = mux_get(client, url + "/pool-next")
      assert_eq(next.status, 200)
      assert_eq(next.body, b"fresh request")
      guard completed.header("x-fixture-socket") is Some(previous) &&
        next.header("x-fixture-socket") is Some(current) else {
        fail("missing fixture socket identity")
      }
      assert_true(previous != current, msg=url)
    })
  }
}

///|
async test "closing client during HTTP2 startup retires the initiating session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_STARTUP_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_STARTUP_CONTROL") is Some(control_url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().timeout_ms(5000)
  defer client.close()
  defer control.close()
  @async.with_task_group(group => {
    let active = group.spawn(() => mux_get(client, url + "/startup-receipt"))
    let ready = mux_get(control, control_url + "/startup-ready")
    assert_eq(ready.body, b"startup observed")
    client.close()
    let released = mux_get(control, control_url + "/startup-release")
    assert_eq(released.body, b"startup released")
    let first = active.wait()
    assert_true(client.h2_mux.is_empty())
    let second = mux_get(client, url + "/startup-receipt")
    let third = mux_get(client, url + "/startup-receipt")
    for response in [first, second, third] {
      assert_eq(response.status, 200)
      assert_eq(response.body, b"startup receipt")
    }
    guard first.header("x-fixture-session") is Some(old_session) &&
      second.header("x-fixture-session") is Some(new_session) else {
      fail("missing negotiated HTTP/2 session identity")
    }
    assert_true(old_session != new_session)
    assert_eq(client.h2_mux.length(), 1)
    assert_eq(third.header("x-fixture-session"), Some(new_session))
  })
}

///|
async test "default HTTP2 reuses a warm origin during another origin startup" {
  guard @env.get_env_var("SHANHAI_H2_MUX_WARM_STARTUP_URL") is Some(starting) &&
    @env.get_env_var("SHANHAI_H2_MUX_WARM_STARTUP_CONTROL") is Some(control_url) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(warm) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  assert_true(starting != warm)
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().timeout_ms(5000)
  defer client.close()
  defer control.close()
  let first = mux_get(client, warm + "/sections")
  assert_eq(first.status, 200)
  assert_eq(first.body, b"books")
  guard first.header("x-fixture-session") is Some(session) else {
    fail("missing warmed HTTP/2 session identity")
  }
  @async.with_task_group(group => {
    let active = group.spawn(() => {
      mux_get(client, starting + "/startup-receipt")
    })
    let ready = mux_get(control, control_url + "/startup-ready")
    assert_eq(ready.body, b"startup observed")
    let same = mux_get(client, warm + "/sections")
    let released = mux_get(control, control_url + "/startup-release")
    assert_eq(released.body, b"startup released")
    let started = active.wait()
    assert_eq(started.status, 200)
    assert_eq(started.body, b"startup receipt")
    assert_eq(same.status, 200)
    assert_eq(same.body, b"books")
    assert_eq(same.header("x-fixture-session"), Some(session))
    assert_true(
      first.header("x-fixture-stream") != same.header("x-fixture-stream"),
    )
    assert_eq(client.h2_mux.length(), 2)
    assert_true(client.h2_mux_admissions.is_empty())
  })
  println(
    "warm HTTP/2 origin reused its same session during another origin's TLS startup",
  )
}
