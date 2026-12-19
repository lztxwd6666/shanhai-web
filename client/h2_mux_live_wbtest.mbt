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
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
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
  @async.sleep(30)
  let after_cancel = mux_text(client, url + "/stats") catch {
    _ => fail("after cancel stats")
  }
  assert_eq(parse_part(after_cancel, "active"), 0)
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
  @async.sleep(60)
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
