///|
async test "proxy authentication sends credentials only to the proxy and reports 407" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(http_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(https_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let proxy = HttpForwardProxy::parse(proxy_url) catch {
    _ => fail("proxy parse")
  }
  let unauthenticated = Client::new().http_forward_proxy(proxy).timeout_ms(2000)
  defer unauthenticated.close()
  let refused = try {
    ignore(
      unauthenticated.send(Request::new(verb="GET", url=http_origin + "/books")),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(refused)
  let wrong = Client::new()
    .http_forward_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "wrong") catch {
      _ => fail("wrong proxy auth builder")
    }
  defer wrong.close()
  let wrong_refused = try {
    ignore(wrong.send(Request::new(verb="GET", url=http_origin + "/books")))
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(wrong_refused)
  let good = Client::new()
    .http_forward_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "s3:cret") catch {
      _ => fail("proxy auth builder")
    }
  defer good.close()
  let forwarded = good.send(
    Request::new(verb="GET", url=http_origin + "/books"),
  ) catch {
    _ => fail("forwarded request")
  }
  assert_eq(forwarded.status, 200)
  assert_eq(forwarded.body, b"forward-ok|seen=no")
  assert_eq(forwarded.header("x-proxy-auth-seen"), Some("yes"))
  // CONNECT: 407 without or with wrong credentials; correct credentials
  // tunnel TLS and never leak the proxy header into the origin request.
  let connect_no_auth = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
  defer connect_no_auth.close()
  let connect_refused = try {
    ignore(
      connect_no_auth.send(
        Request::new(verb="GET", url=https_origin + "/secure"),
      ),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(connect_refused)
  let connect_wrong = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "wrong") catch {
      _ => fail("CONNECT wrong auth builder")
    }
  defer connect_wrong.close()
  let connect_wrong_refused = try {
    ignore(
      connect_wrong.send(Request::new(verb="GET", url=https_origin + "/secure")),
    )
    false
  } catch {
    ClientError::Connect(message) => message.contains("407")
    _ => false
  }
  assert_true(connect_wrong_refused)
  let secure = Client::new()
    .tls_root(ca)
    .https_connect_proxy(proxy)
    .timeout_ms(2000)
    .proxy_auth("ada", "s3:cret") catch {
      _ => fail("CONNECT auth builder")
    }
  defer secure.close()
  let secure_response = secure.send(
    Request::new(verb="GET", url=https_origin + "/secure"),
  ) catch {
    _ => fail("secure request")
  }
  assert_eq(secure_response.status, 200)
  assert_eq(secure_response.body, b"secure-ok|seen=no")
}

///|
async test "authenticated CONNECT carries default conditional GET over verified HTTP/2" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let url = origin + "/books"
  let ordinary = client.send(Request::new(verb="GET", url~))
  assert_eq(ordinary.status, 200)
  assert_eq(ordinary.body, b"h2 secure")
  guard ordinary.header("etag") is Some(tag) else { fail("missing entity tag") }
  let revalidated = client.send(
    Request::new(verb="GET", url~).header("If-None-Match", tag),
  )
  assert_eq(revalidated.status, 304)
  assert_eq(revalidated.header("content-length"), Some("9"))
  assert_eq(revalidated.body, b"")
  for response in [ordinary, revalidated] {
    assert_eq(response.header("x-origin-alpn"), Some("h2"))
    assert_eq(response.header("x-origin-proxy-auth"), Some("absent"))
    assert_eq(response.header("x-fixture-tunnel"), Some("yes"))
  }
}

///|
async test "authenticated CONNECT follows a same-origin HTTP/2 redirect on a fresh tunnel" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let result = client.send(
    Request::new(verb="GET", url=origin + "/redirect-start"),
  )
  assert_eq(result.status, 200)
  assert_eq(result.url, origin + "/redirect-receipt")
  assert_eq(result.body, b"receipt on fresh tunnel")
  assert_eq(result.header("x-origin-alpn"), Some("h2"))
  assert_eq(result.header("x-origin-proxy-auth"), Some("absent"))
  assert_eq(result.header("x-fixture-connects"), Some("2"))
}

///|
async test "authenticated CONNECT buffered POST follows 303 as a fresh receipt GET" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let receipt = client.send(
    Request::new(verb="POST", url=origin + "/tunnel-save")
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(b"{\"title\":\"Oak\"}"),
  )
  assert_eq(receipt.status, 200)
  assert_eq(receipt.url, origin + "/tunnel-saved")
  assert_eq(receipt.body, b"receipt: one POST, one GET, two tunnels")
  assert_eq(receipt.header("x-origin-alpn"), Some("h2"))
  assert_eq(receipt.header("x-fixture-connects"), Some("2"))
  println(
    "verified buffered POST and 303 receipt GET over two authenticated HTTP/2 tunnels",
  )
}

///|
async test "authenticated CONNECT variant leaves the warm direct HTTP/2 pool intact" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let direct = Client::new().tls_root(ca).timeout_ms(5000)
  defer direct.close()
  let request = Request::new(verb="GET", url=origin + "/books")
  let initial = direct.send(request)
  assert_eq(direct.pool_size(), 1)
  let tunneled = direct
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
  let through = tunneled.send(request)
  assert_eq(direct.pool_size(), 1)
  let reused = direct.send(request)
  for response in [initial, through, reused] {
    assert_eq(response.status, 200)
    assert_eq(response.url, origin + "/books")
    assert_eq(response.body, b"h2 secure")
    assert_eq(response.header("x-origin-alpn"), Some("h2"))
  }
  guard initial.header("x-origin-session") is Some(direct_session) &&
    through.header("x-origin-session") is Some(tunnel_session) else {
    fail("missing HTTP/2 peer session identities")
  }
  assert_true(direct_session != tunnel_session)
  assert_eq(reused.header("x-origin-session"), Some(direct_session))
  assert_eq(initial.header("x-origin-stream"), Some("1"))
  assert_eq(through.header("x-origin-stream"), Some("1"))
  assert_eq(reused.header("x-origin-stream"), Some("3"))
  assert_eq(initial.header("x-fixture-tunnel"), Some("no"))
  assert_eq(through.header("x-fixture-tunnel"), Some("yes"))
  assert_eq(reused.header("x-fixture-tunnel"), Some("no"))
  assert_eq(direct.pool_size(), 1)
  println(
    "verified warm direct HTTP/2 reuse around a distinct authenticated CONNECT session",
  )
}

///|
async test "authenticated CONNECT buffered PUT updates and reads back on both transports" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  for origin in [h2_origin, h1_origin] {
    let url = origin + "/tunnel-put"
    let body = b"{\"title\":\"Oak\"}"
    let updated = client.send(
      Request::new(verb="PUT", url~)
      .header("Content-Type", "application/json")
      .body(body),
    )
    assert_eq(updated.status, 200)
    assert_eq(updated.body, b"updated")
    let receipt = client.send(Request::new(verb="GET", url~))
    assert_eq(receipt.status, 200)
    assert_eq(receipt.body, body)
    assert_true(
      updated.header("x-fixture-tunnel") != receipt.header("x-fixture-tunnel"),
    )
  }
}

///|
async test "authenticated CONNECT default methods complete a catalog lifecycle" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let url = origin + "/tunnel-catalog"
    let revised = b"{\"title\":\"Revised\",\"edition\":2}"
    let cases = [
      (Request::new(verb="OPTIONS", url~), 204, b""),
      (Request::new(verb="POST", url~), 201, b"created catalog draft"),
      (
        Request::new(verb="PATCH", url~)
        .header("Content-Type", "application/json")
        .body(b"{\"title\":\"Revised\"}"),
        200,
        revised,
      ),
      (Request::new(verb="GET", url~), 200, revised),
      (
        Request::new(verb="DELETE", url~).header("Accept", "text/plain"),
        204,
        b"",
      ),
      (Request::new(verb="GET", url~), 404, b""),
    ]
    let tunnels : Array[String] = []
    for (request, status, body) in cases {
      let response = client.send(request)
      assert_eq(response.status, status)
      assert_eq(response.body, body)
      assert_eq(response.header("x-origin-alpn"), Some(protocol))
      if request.verb == "OPTIONS" {
        assert_eq(
          response.header("allow"),
          Some("GET, OPTIONS, POST, PATCH, DELETE"),
        )
      }
      guard response.header("x-fixture-tunnel") is Some(tunnel) else {
        fail("catalog response lacked a tunnel witness")
      }
      assert_false(tunnels.contains(tunnel))
      tunnels.push(tunnel)
    }
    assert_eq(client.pool_size(), 0)
    println(
      "CONNECT catalog " + protocol + ": five methods over six distinct tunnels",
    )
  }
}

///|
async test "Client send_upload streams through authenticated CONNECT on h1 and h2" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(control_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let control = Client::new().timeout_ms(5000)
  defer control.close()
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  for
    (origin, suffix, protocol) in [
      (h1_origin, "h1", "http/1.1"),
      (h2_origin, "h2", "h2"),
    ] {
    let mut pulls = 0
    let receipt = client.send_upload(
      Request::new(verb="POST", url=origin + "/tunnel-upload").header(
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
              url=control_origin + "/tunnel-upload-ready-" + suffix,
            ),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first chunk received")
          Some(b"second")
        }
      },
    )
    assert_eq(pulls, 2)
    assert_eq(receipt.status, 201)
    assert_eq(receipt.body, b"verified tunnel upload")
    assert_eq(receipt.header("x-fixture-tunnel"), Some("yes"))
    assert_eq(receipt.header("x-origin-alpn"), Some(protocol))
  }
}

///|
async test "Client send_stream streams through authenticated CONNECT to producer EOF" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(control_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let control = Client::new().timeout_ms(5000)
  defer control.close()
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .timeout_ms(5000)
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  for
    (origin, suffix, protocol) in [
      (h1_origin, "h1", "http/1.1"),
      (h2_origin, "h2", "h2"),
    ] {
    let mut pulls = 0
    let receipt = client.send_stream(
      Request::new(verb="POST", url=origin + "/tunnel-upload-unknown").header(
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
                url=control_origin +
                  "/tunnel-upload-ready-" +
                  suffix +
                  "-unknown",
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
    assert_eq(receipt.body, b"verified tunnel upload")
    assert_eq(receipt.header("x-fixture-tunnel"), Some("yes"))
    assert_eq(receipt.header("x-origin-alpn"), Some(protocol))
    assert_eq(client.pool_size(), 0)
  }
}

///|
async test "Client send_upload streams through an authenticated HTTP forward proxy" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let direct = Client::new().timeout_ms(5000)
  defer direct.close()
  let client = direct
    .http_forward_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let jar = origin + "/plain-upload-jar"
  let initial = direct.send(Request::new(verb="GET", url=jar))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"light preference saved")
  let mut pulls = 0
  let receipt = client.send_upload(
    Request::new(verb="PUT", url=origin + "/forward-upload?batch=7").header(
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
        let ready = direct.send(
          Request::new(verb="GET", url=origin + "/forward-upload-ready"),
        )
        assert_eq(ready.status, 200)
        assert_eq(ready.body, b"first forwarded chunk received")
        Some(b"second")
      }
    },
  )
  assert_eq(pulls, 2)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified forwarded streaming receipt")
  let readback = direct.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
}

///|
async test "Client send_stream streams through an authenticated HTTP forward proxy" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let direct = Client::new().timeout_ms(5000)
  defer direct.close()
  let client = direct
    .http_forward_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
  defer client.close()
  let jar = origin + "/plain-upload-jar"
  let initial = direct.send(Request::new(verb="GET", url=jar))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"light preference saved")
  let pool_size = client.pool_size()
  let mut pulls = 0
  let receipt = client.send_stream(
    Request::new(verb="PUT", url=origin + "/forward-upload-unknown?batch=7").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => {
          let ready = direct.send(
            Request::new(
              verb="GET",
              url=origin + "/forward-upload-ready-unknown",
            ),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first forwarded chunk received")
          Some(b"second")
        }
        3 => None
        _ => fail("producer pulled after EOF")
      }
    },
  )
  assert_eq(pulls, 3)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified forwarded streaming receipt")
  assert_eq(client.pool_size(), pool_size)
  let readback = direct.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
}

///|
async test "Client send_stream streams plain HTTP through producer EOF" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(5000)
  defer client.close()
  let control = Client::new().timeout_ms(5000)
  defer control.close()
  let jar = origin + "/plain-upload-jar"
  let initial = client.send(Request::new(verb="GET", url=jar))
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"light preference saved")
  let mut pulls = 0
  let receipt = client.send_stream(
    Request::new(verb="PUT", url=origin + "/plain-upload-receipt-unknown").header(
      "Accept", "text/plain",
    ),
    content_type="application/octet-stream",
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => {
          let ready = control.send(
            Request::new(verb="GET", url=origin + "/plain-upload-ready-unknown"),
          )
          assert_eq(ready.status, 200)
          assert_eq(ready.body, b"first plain chunk received")
          Some(Bytes::make(16384, b'x'))
        }
        3 => None
        _ => fail("producer pulled after EOF")
      }
    },
  )
  assert_eq(pulls, 3)
  assert_eq(receipt.status, 201)
  assert_eq(receipt.body, b"verified plain streaming receipt")
  let readback = client.send(Request::new(verb="GET", url=jar))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"dark preference retained")
}

///|
async test "default request correlation survives a same-origin 303 receipt" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(tunnel_h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(tunnel_h1) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(direct_h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let direct = Client::new().tls_root(ca).timeout_ms(5000)
  defer direct.close()
  let tunnel = direct
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
  defer tunnel.close()
  for
    (client, origin, protocol, route) in [
      (tunnel, tunnel_h2, "h2", "two tunnels"),
      (tunnel, tunnel_h1, "http/1.1", "two tunnels"),
      (direct, direct_h2, "h2", "same session"),
    ] {
    let id = "catalog-ops.42_A"
    let received = client.send(
      Request::new(verb="POST", url=origin + "/correlation-submit")
      .header("x-ReQuEsT-Id", id)
      .header("Accept", "text/plain")
      .header("Content-Type", "application/json")
      .body(b"{\"title\":\"Oak\"}"),
    ) catch {
      ClientError::Io(message) => fail(protocol + " " + route + ": " + message)
      err => raise err
    }
    assert_eq(received.status, 200)
    assert_eq(received.url, origin + "/correlation-receipt")
    assert_eq(received.body, b"correlated receipt: one POST, one GET")
    assert_eq(received.header("x-request-id"), Some(id))
    assert_eq(received.header("x-fixture-protocol"), Some(protocol))
    assert_eq(received.header("x-fixture-route"), Some(route))
    println("request correlation " + protocol + ": POST then GET over " + route)
  }
}

///|
async test "default verified bearer authorizes a same-origin 303 receipt" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(tunnel_h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTPS") is Some(tunnel_h1) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(direct_h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let direct = Client::new().tls_root(ca).timeout_ms(5000)
  defer direct.close()
  let tunnel = direct
    .https_connect_proxy(HttpForwardProxy::parse(proxy_url))
    .proxy_auth("ada", "s3:cret")
  defer tunnel.close()
  for
    (client, origin, protocol, route) in [
      (tunnel, tunnel_h2, "h2", "two tunnels"),
      (tunnel, tunnel_h1, "http/1.1", "two tunnels"),
      (direct, direct_h2, "h2", "same session"),
    ] {
    let received = client.send(
      Request::new(verb="POST", url=origin + "/bearer-submit")
      .header("aUtHoRiZaTiOn", "Bearer fixture.origin_42~==")
      .header("Accept", "text/plain")
      .header("Content-Type", "application/json")
      .body(b"{\"title\":\"Oak\"}"),
    ) catch {
      ClientError::Io(message) => fail(protocol + " " + route + ": " + message)
      err => raise err
    }
    assert_eq(received.status, 200)
    assert_eq(received.url, origin + "/bearer-receipt")
    assert_eq(received.body, b"authenticated receipt: one POST, one GET")
    assert_eq(received.header("x-fixture-protocol"), Some(protocol))
    assert_eq(received.header("x-fixture-route"), Some(route))
    println(
      "verified origin bearer " + protocol + ": POST then GET over " + route,
    )
  }
}

///|
async test "default buffered forward POST follows 303 to a fresh proxied receipt GET" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let proxy = HttpForwardProxy::parse(proxy_url)
  let client = Client::new()
    .with_scoped_cookies()
    .http_forward_proxy(proxy)
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let initial = client.send(
    Request::new(verb="GET", url=origin + "/buffered-forward/start"),
  )
  assert_eq(initial.status, 200)
  assert_eq(initial.body, b"preference started")
  let request = Request::new(
      verb="POST",
      url=origin + "/buffered-forward/drafts?mode=receipt",
    )
    .header("Content-Type", "application/json")
    .body(b"{\"title\":\"Oak\"}")
  let received = client.send(request)
  assert_eq(received.status, 200)
  assert_eq(received.url, origin + "/buffered-forward/receipt")
  assert_eq(received.body, b"buffered receipt: one POST, one GET")
  assert_eq(received.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(received.header("x-fixture-proxy-receipt"), Some("fresh"))
  assert_eq(client.pool_size(), 0)
  println(
    "buffered HTTP forward: one POST, one receipt GET on a fresh proxy connection",
  )
}
