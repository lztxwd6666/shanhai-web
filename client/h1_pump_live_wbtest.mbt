///|
async test "Client send_upload streams two chunks before a normal TLS receipt" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer control.close()
  for mode in ["fixed", "chunked", "empty", "eof", "h2"] {
    let origin = if mode == "h2" { h2_origin } else { origin }
    let client = Client::new()
      .tls_root(ca)
      .timeout_ms(5000)
      .max_body_bytes(1024L)
    defer client.close()
    let jar = origin + "/pump-jar?mode=" + mode
    let initial = client.send(Request::new(verb="GET", url=jar))
    assert_eq(initial.status, 200)
    assert_eq(initial.body, b"light preference saved")
    let mut pulls = 0
    let response = client.send_upload(
      Request::new(verb="POST", url=origin + "/pump-receipt?mode=" + mode).header(
        "Accept", "text/plain",
      ),
      content_type="application/octet-stream",
      content_length=12L,
      next_chunk=() => {
        pulls += 1
        if pulls == 1 {
          Some(b"first ")
        } else {
          assert_eq(pulls, 2)
          let ready = control.send(
            Request::new(
              verb="GET",
              url=origin + "/pump-first-chunk?mode=" + mode,
            ),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first chunk received")
          Some(b"second")
        }
      },
    )
    assert_eq(pulls, 2)
    let readback = client.send(Request::new(verb="GET", url=jar))
    assert_eq(readback.status, 200)
    assert_eq(readback.body, b"dark preference retained")
    if mode == "empty" {
      assert_eq(response.status, 204)
      assert_eq(response.body, b"")
    } else {
      assert_eq(response.status, 201)
      assert_eq(response.body, b"verified streaming receipt")
    }
    if mode == "chunked" {
      assert_eq(response.header("transfer-encoding"), Some("chunked"))
      assert_eq(response.header("x-receipt"), None)
    }
    if mode == "eof" {
      assert_eq(response.header("content-length"), None)
      assert_eq(response.header("transfer-encoding"), None)
    }
    if mode == "h2" {
      assert_eq(response.header("x-fixture-protocol"), Some("h2"))
      guard initial.header("x-fixture-session") is Some(session) else {
        fail("missing H2 checkout session")
      }
      assert_eq(response.header("x-fixture-session"), Some(session))
      assert_eq(readback.header("x-fixture-session"), Some(session))
    }
  }
}

///|
async test "Client send_upload retains the strict HTTP2 upload EOF contract" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let mut pulls = 0
  let response = client.send_h2_upload(
    Request::new(verb="POST", url=origin + "/echo-size"),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => Some(b"second")
        _ => None
      }
    },
  )
  assert_eq(response.status, 200)
  assert_eq(response.body, b"12|102|100")
  assert_eq(pulls, 3)
  assert_eq(client.pool_size(), 1)
}

///|
async test "Client send_upload streams on idle checkout with a same-client nested GET" {
  guard @env.get_env_var("SHANHAI_H2_MUX_UPLOAD_ONE_SLOT_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let jar = origin + "/pump-jar?mode=h2-nested"
  let seed = client.send(Request::new(verb="GET", url=jar))
  assert_eq(seed.status, 200)
  assert_eq(seed.body, b"light preference saved")
  guard seed.header("x-fixture-session") is Some(seed_session) else {
    fail("missing initial session")
  }
  let mut replacement = None
  let mut pulls = 0
  let receipt = client.send_upload(
    Request::new(verb="POST", url=origin + "/pump-receipt?mode=h2-nested").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      if pulls == 1 {
        Some(b"first ")
      } else {
        assert_eq(pulls, 2)
        let ready = client.send(
          Request::new(
            verb="GET",
            url=origin + "/pump-first-chunk?mode=h2-nested",
          ),
        )
        assert_eq(ready.status, 200)
        assert_eq(ready.body, b"first chunk received")
        replacement = ready.header("x-fixture-session")
        assert_true(replacement is Some(_) && replacement != Some(seed_session))
        Some(b"second")
      }
    },
  )
  assert_eq(pulls, 2)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified streaming receipt")
  assert_eq(receipt.header("x-fixture-session"), Some(seed_session))
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
  assert_eq(readback.header("x-fixture-session"), replacement)
  assert_eq(client.pool_size(), 1)
}

///|
async test "Client send_stream borrows idle HTTP2 exclusively through EOF" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_UPLOAD_ONE_SLOT_URL") is Some(one_slot) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer control.close()
  for (target, nested) in [(origin, false), (one_slot, true)] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    let mode = if nested { "h2-unknown-nested" } else { "h2-unknown" }
    let jar = target + "/pump-jar?mode=" + mode
    let seed = client.send(Request::new(verb="GET", url=jar))
    assert_eq(seed.status, 200)
    assert_eq(seed.body, b"light preference saved")
    guard seed.header("x-fixture-session") is Some(session) else {
      fail("missing H2 seed session")
    }
    let mut replacement = None
    let mut pulls = 0
    let receipt = client.send_stream(
      Request::new(verb="POST", url=target + "/pump-receipt?mode=" + mode).header(
        "Accept", "text/plain",
      ),
      content_type="application/octet-stream",
      next_chunk=() => {
        pulls += 1
        match pulls {
          1 => Some(b"first ")
          2 => {
            let reader = if nested { client } else { control }
            let ready = reader.send(
              Request::new(
                verb="GET",
                url=target + "/pump-first-chunk?mode=" + mode,
              ),
            )
            assert_eq(ready.status, 200)
            assert_eq(ready.body, b"first chunk received")
            if nested {
              replacement = ready.header("x-fixture-session")
              assert_true(
                replacement is Some(_) && replacement != Some(session),
              )
            }
            Some(b"second")
          }
          3 => None
          _ => fail("producer pulled after EOF")
        }
      },
    )
    assert_eq(pulls, 3)
    assert_eq(receipt.status, 201)
    assert_eq(receipt.body, b"verified streaming receipt")
    assert_eq(receipt.header("x-fixture-session"), Some(session))
    let pooled = client.pool_size()
    assert_true(pooled == 0 || pooled == 1)
    let readback = client.send(Request::new(verb="GET", url=jar))
    assert_eq(readback.status, 200)
    assert_eq(readback.body, b"dark preference retained")
    assert_eq(readback.header("x-fixture-upload-count"), Some("1"))
    if nested {
      assert_eq(pooled, 1)
      assert_eq(readback.header("x-fixture-session"), replacement)
      println(
        "warm unknown HTTPS upload h2: nested GET and readback on replacement",
      )
    } else if pooled == 1 {
      assert_eq(readback.header("x-fixture-session"), Some(session))
      println("warm unknown HTTPS upload h2: GET, POST, GET on one session")
    } else {
      assert_true(
        readback.header("x-fixture-session") is Some(_) &&
        readback.header("x-fixture-session") != Some(session),
      )
      println(
        "warm unknown HTTPS upload h2: seed and upload shared; readback fresh",
      )
    }
  }
}

///|
async test "Client send_upload streams zero bytes without pulling the producer" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let mut pulls = 0
    let receipt = client.send_upload(
      Request::new(verb="POST", url=origin + "/zero-upload-receipt"),
      content_type="application/octet-stream",
      content_length=0L,
      next_chunk=() => {
        pulls += 1
        None
      },
    )
    assert_eq(pulls, 0)
    assert_eq(receipt.status, 202)
    assert_eq(receipt.body, b"empty upload accepted")
    assert_eq(receipt.header("x-fixture-protocol"), Some(protocol))
  }
}

///|
async test "Client send_upload streams PUT then PATCH with verified readback" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let url = origin + "/stream-edit/7"
    for
      (verb, first, second, expected) in [
        (
          "PUT", b"{\"title\":", b"\"Oak\",\"stock\":2}", b"{\"title\":\"Oak\",\"stock\":2}",
        ),
        ("PATCH", b"{\"stock\":", b"3}", b"{\"title\":\"Oak\",\"stock\":3}"),
      ] {
      let mut pulls = 0
      let receipt = client.send_upload(
        Request::new(verb~, url~),
        content_type="application/json",
        content_length=first.length().to_int64() + second.length().to_int64(),
        next_chunk=() => {
          pulls += 1
          if pulls == 1 {
            Some(first)
          } else {
            assert_eq(pulls, 2)
            let ready = client.send(
              Request::new(
                verb="GET",
                url=origin + "/stream-edit-ready?verb=" + verb,
              ),
            )
            assert_eq(ready.status, 200)
            assert_eq(ready.body, b"first edit chunk received")
            Some(second)
          }
        },
      )
      assert_eq(pulls, 2)
      assert_eq(receipt.status, 200)
      assert_eq(receipt.body, b"edit saved")
      assert_eq(receipt.header("x-fixture-protocol"), Some(protocol))
      let item = client.send(Request::new(verb="GET", url~))
      assert_eq(item.status, 200)
      assert_eq(item.body, expected)
    }
  }
}

///|
async test "Client send_upload streams cleartext HTTP1 PUT then reads back a cookie" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(5000)
  defer client.close()
  let jar = origin + "/plain-upload-jar"
  let initial = client.send(Request::new(verb="GET", url=jar))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"light preference saved")
  let mut pulls = 0
  let receipt = client.send_upload(
    Request::new(verb="PUT", url=origin + "/plain-upload-receipt").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      if pulls == 1 {
        Some(b"first ")
      } else {
        assert_eq(pulls, 2)
        let ready = client.send(
          Request::new(verb="GET", url=origin + "/plain-upload-ready"),
        )
        assert_eq(ready.status, 200)
        assert_eq(ready.body, b"first plain chunk received")
        Some(b"second")
      }
    },
  )
  assert_eq(pulls, 2)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified plain streaming receipt")
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
}

///|
async test "Client send_upload streams on one direct HTTPS HTTP1 socket with GET readback" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  defer control.close()
  let jar = origin + "/pump-jar?mode=reuse"
  let seed = client.send(Request::new(verb="GET", url=jar))
  assert_eq(seed.status, 200)
  assert_eq(seed.body, b"light preference saved")
  guard seed.header("x-fixture-socket") is Some(socket) else {
    fail("missing seed socket")
  }
  let mut pulls = 0
  let receipt = client.send_upload(
    Request::new(verb="POST", url=origin + "/pump-receipt?mode=reuse").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      if pulls == 1 {
        Some(b"first ")
      } else {
        assert_eq(pulls, 2)
        let ready = control.send(
          Request::new(verb="GET", url=origin + "/pump-first-chunk?mode=reuse"),
        )
        assert_eq(ready.status, 200)
        assert_eq(ready.body, b"first chunk received")
        Some(b"second")
      }
    },
  )
  assert_eq(pulls, 2)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified streaming receipt")
  assert_eq(receipt.header("x-fixture-socket"), Some(socket))
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
  assert_eq(readback.header("x-fixture-socket"), Some(socket))
}

///|
async test "Client send_stream streams on an idle verified HTTPS HTTP1 socket" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  defer control.close()
  let jar = origin + "/pump-jar?mode=warm-unknown"
  let seed = client.send(Request::new(verb="GET", url=jar))
  assert_eq(seed.status, 200)
  assert_eq(seed.body, b"light preference saved")
  guard seed.header("x-fixture-socket") is Some(socket) else {
    fail("missing seed socket")
  }
  let mut pulls = 0
  let receipt = client.send_stream(
    Request::new(verb="POST", url=origin + "/pump-receipt?mode=warm-unknown").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => {
          let ready = control.send(
            Request::new(
              verb="GET",
              url=origin + "/pump-first-chunk?mode=warm-unknown",
            ),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first chunk received")
          Some(b"second")
        }
        3 => None
        _ => fail("producer pulled after EOF")
      }
    },
  )
  assert_eq(pulls, 3)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified streaming receipt")
  assert_eq(receipt.header("x-fixture-socket"), Some(socket))
  let pooled = client.pool_size()
  assert_true(pooled == 0 || pooled == 1)
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
  assert_eq(readback.header("x-fixture-upload-count"), Some("1"))
  guard readback.header("x-fixture-socket") is Some(readback_socket) else {
    fail("missing readback socket")
  }
  if pooled == 1 {
    assert_eq(readback_socket, socket)
    println("warm unknown HTTPS upload http/1.1: GET, POST, GET on one socket")
  } else {
    assert_true(socket != readback_socket)
    println(
      "warm unknown HTTPS upload http/1.1: seed and upload shared; readback fresh",
    )
  }
}

///|
async test "Client send_upload streams on a fresh HTTPS HTTP1 socket after ordinary idle close" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  defer control.close()
  let jar = origin + "/pump-jar?mode=idle-retire"
  let seed = client.send(Request::new(verb="GET", url=jar))
  assert_eq(seed.status, 200)
  assert_eq(seed.body, b"light preference saved")
  guard seed.header("x-fixture-socket") is Some(old_socket) &&
    client.negotiated_idle.get((origin_of(Url::parse(origin)), ca))
    is Some([lease]) else {
    fail("missing idle fixture socket")
  }
  assert_eq(lease.direct_h1_socket_state(), 1)
  let closed = control.send(
    Request::new(verb="GET", url=origin + "/pump-retire-idle?mode=idle-retire"),
  )
  assert_eq(closed.body, b"idle connection closed normally")
  // Observe the ordinary peer close reaching this socket without pulling
  // bytes out of the TLS stream or imposing a fixed timing assertion.
  @async.with_timeout(
    2000,
    () => {
      while lease.direct_h1_socket_state() == 1 {
        @async.sleep(1)
      }
    },
    error=ClientError::Timeout,
  )
  assert_eq(lease.direct_h1_socket_state(), 0)
  let mut pulls = 0
  let receipt = client.send_upload(
    Request::new(verb="POST", url=origin + "/pump-receipt?mode=idle-retire").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    content_length=12L,
    next_chunk=() => {
      pulls += 1
      if pulls == 1 {
        Some(b"first ")
      } else {
        assert_eq(pulls, 2)
        let ready = control.send(
          Request::new(
            verb="GET",
            url=origin + "/pump-first-chunk?mode=idle-retire",
          ),
        )
        assert_eq(ready.body, b"first chunk received")
        Some(b"second")
      }
    },
  )
  assert_eq(pulls, 2)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified streaming receipt")
  guard receipt.header("x-fixture-socket") is Some(new_socket) else {
    fail("missing upload fixture socket")
  }
  assert_true(new_socket != old_socket)
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
}

///|
async test "Client send_upload streams on a cold HTTPS lease then safely reuses or retires it" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer control.close()
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    assert_eq(client.pool_size(), 0)
    let mut pulls = 0
    let receipt = client.send_upload(
      Request::new(verb="POST", url=origin + "/cold-upload"),
      content_type="application/octet-stream",
      content_length=12L,
      next_chunk=() => {
        pulls += 1
        if pulls == 1 {
          Some(b"first ")
        } else {
          assert_eq(pulls, 2)
          let ready = control.send(
            Request::new(verb="GET", url=origin + "/cold-upload-ready"),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first cold upload chunk received")
          Some(b"second")
        }
      },
    )
    assert_eq(pulls, 2)
    assert_eq(receipt.status, 201)
    assert_eq(receipt.body, b"verified cold upload receipt")
    guard receipt.header("x-fixture-socket") is Some(socket) else {
      fail("missing cold upload socket marker")
    }
    assert_eq(receipt.header("x-fixture-protocol"), Some(protocol))
    let pooled = client.pool_size()
    if protocol == "http/1.1" {
      // A clean snapshot is only opportunistic: queued TLS bytes or a local
      // write acknowledgement still pending at completion can retire a lease.
      assert_true(pooled == 0 || pooled == 1)
    } else {
      assert_eq(pooled, 1)
    }
    let readback = client.send(
      Request::new(verb="GET", url=origin + "/cold-upload-readback"),
    )
    assert_eq(readback.status, 200)
    assert_eq(readback.body, b"cold upload cookie retained")
    assert_eq(readback.header("x-fixture-upload-count"), Some("1"))
    guard readback.header("x-fixture-socket") is Some(readback_socket) else {
      fail("missing cold readback fixture socket")
    }
    if pooled == 1 {
      assert_eq(readback_socket, socket)
      println("cold HTTPS upload " + protocol + ": same socket")
    } else {
      assert_true(readback_socket != socket)
      println(
        "cold HTTPS upload " + protocol + ": retired, fresh readback socket",
      )
    }
  }
}

///|
async test "Client send_stream streams through producer EOF without declaring a length" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_UNKNOWN_UPLOAD_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let control = Client::new().tls_root(ca).timeout_ms(5000)
  defer control.close()
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    let mut pulls = 0
    let receipt = client.send_stream(
      Request::new(verb="POST", url=origin + "/unknown-upload"),
      content_type="application/octet-stream",
      next_chunk=() => {
        pulls += 1
        match pulls {
          1 => Some(b"first ")
          2 => {
            let ready = control.send(
              Request::new(verb="GET", url=origin + "/unknown-upload-ready"),
            )
            assert_eq(ready.status, 200)
            assert_eq(ready.body, b"first unknown upload chunk received")
            Some(b"second")
          }
          3 => None
          _ => fail("producer pulled after EOF")
        }
      },
    )
    assert_eq(pulls, 3)
    assert_eq(receipt.status, 201)
    assert_eq(receipt.body, b"verified unknown upload receipt")
    assert_eq(receipt.header("x-fixture-protocol"), Some(protocol))
    if protocol == "h2" {
      assert_eq(receipt.header("x-fixture-initial-window"), Some("12"))
    }
    let pooled = client.pool_size()
    assert_true(pooled == 0 || pooled == 1)
    guard receipt.header("x-fixture-socket") is Some(socket) else {
      fail("missing unknown upload connection marker")
    }
    let readback = client.send(
      Request::new(verb="GET", url=origin + "/unknown-upload-readback"),
    )
    assert_eq(readback.status, 200)
    assert_eq(readback.body, b"cold upload cookie retained")
    assert_eq(readback.header("x-fixture-upload-count"), Some("1"))
    guard readback.header("x-fixture-socket") is Some(readback_socket) else {
      fail("missing unknown readback connection marker")
    }
    if pooled == 1 {
      assert_eq(readback_socket, socket)
      println("unknown HTTPS upload " + protocol + ": same connection")
    } else {
      assert_true(readback_socket != socket)
      println(
        "unknown HTTPS upload " +
        protocol +
        ": retired, fresh readback connection",
      )
    }
  }
}
