///|
async test "Client opt-in verified HTTPS HTTP/2 interoperates with Node" {
  guard @env.get_env_var("SHANHAI_H2_TLS_PROOF_PORT") is Some(raw) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  let resolve_origin = @env.get_env_var("SHANHAI_H2_TLS_PROOF_ORIGIN")
    is Some("1")
  let large_post = @env.get_env_var("SHANHAI_H2_TLS_PROOF_LARGE_POST")
    is Some("1")
  let post = @env.get_env_var("SHANHAI_H2_TLS_PROOF_POST") is Some("1")
  let head = @env.get_env_var("SHANHAI_H2_TLS_PROOF_HEAD") is Some("1")
  let redirect = @env.get_env_var("SHANHAI_H2_TLS_PROOF_REDIRECT") is Some("1")
  let asset = @env.get_env_var("SHANHAI_H2_TLS_PROOF_ASSET").unwrap_or("")
  let default_client = @env.get_env_var("SHANHAI_H2_TLS_PROOF_DEFAULT")
    is Some("1")
  let cap = match asset {
    "exact" => 70_000L
    "one-short" => 69_999L
    _ => if head && !default_client { 0L } else { 5L }
  }
  assert_false(post && head)
  let client = Client::new().timeout_ms(4000).max_body_bytes(cap)
  let trusted = if ca.is_empty() { client } else { client.tls_root(ca) }
  let request = if resolve_origin && !post {
    let path = if redirect { "/library/old" } else { "/catalog" }
    Request::new(
      verb=if head { "HEAD" } else { "GET" },
      url="https://localhost:\{port}" + path,
    )
  } else if post {
    {
      verb: "POST",
      url: if resolve_origin {
        "https://localhost:\{port}/catalog"
      } else {
        "https://localhost/catalog"
      },
      headers: [
        (
          "Content-Type",
          if large_post {
            "application/octet-stream"
          } else {
            "application/json"
          },
        ),
      ],
      body: if large_post {
        b"catalog:" + Bytes::make(20468, b'x') + b"done"
      } else {
        b"{\"book\":7}"
      },
    }
  } else {
    Request::new(
      verb=if head { "HEAD" } else { "GET" },
      url=if asset == "exact" || asset == "one-short" {
        "https://localhost/assets/catalog.txt"
      } else if redirect {
        "https://localhost/library/old"
      } else {
        "https://localhost/catalog"
      },
    )
  }
  let request = if @env.get_env_var("SHANHAI_H2_TLS_PROOF_ACCEPT") is Some("1") {
    request.header("Accept", "application/json, text/plain;q=0.5")
  } else {
    request
  }
  let use_proxy = @env.get_env_var("SHANHAI_H2_TLS_PROOF_PROXY") is Some("1")
  if asset == "one-short" {
    let refused = try {
      ignore(
        trusted.send_https2_once(
          request,
          peer="127.0.0.1:\{port}",
          http_connect=use_proxy,
        ),
      )
      false
    } catch {
      ClientError::Io(_) => true
      _ => false
    }
    assert_true(refused)
    return
  }
  let peer = "127.0.0.1:\{port}"
  let default_client = @env.get_env_var("SHANHAI_H2_TLS_PROOF_DEFAULT")
    is Some("1")
  let result = if default_client && use_proxy {
    let proxied = trusted.https_connect_proxy(
      HttpForwardProxy::parse("http://" + peer),
    )
    let response = proxied.send(request)
    assert_eq(proxied.pool_size(), 0)
    response
  } else if default_client {
    trusted.send(request)
  } else if resolve_origin && redirect {
    trusted.send_https2_follow_same_origin(request, max_hops=1)
  } else if resolve_origin {
    trusted.send_https2(request)
  } else if redirect {
    trusted.send_https2_follow_same_origin(
      request,
      peer~,
      max_hops=1,
      http_connect=use_proxy,
    )
  } else {
    trusted.send_https2_once(request, peer~, http_connect=use_proxy)
  }
  if resolve_origin && redirect {
    assert_eq(result.url, "https://localhost:\{port}/catalog?sort=title")
  } else if resolve_origin {
    assert_eq(result.url, "https://localhost:\{port}/catalog")
  } else if redirect {
    assert_eq(result.url, "https://localhost/catalog?sort=title")
  }
  assert_eq(result.status, if post { 201 } else { 200 })
  if head && !(default_client && redirect) {
    assert_eq(result.header("content-length"), Some("42"))
    assert_eq(result.body, b"")
  } else if asset == "exact" {
    assert_eq(result.header("content-length"), Some("70000"))
    assert_true(
      result.body == b"catalog:" + Bytes::make(69_988, b'x') + b"end\n",
    )
  } else {
    assert_eq(result.body, if post { b"saved" } else { b"books" })
  }
}

///|
async test "one-shot HTTPS HTTP/2 rejects unsupported options before acquiring a peer" {
  let headers = Request::new(verb="GET", url="https://example.test/").header(
    "x-example", "text/plain",
  )
  let client = Client::new()
  let rejected = try {
    ignore(client.send_https2_once(headers, peer="not-a-numeric-peer"))
    false
  } catch {
    ClientError::Io(_) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "HTTPS HTTP/2 POST requires a single Content-Type and bounded body" {
  let post = Request::new(verb="POST", url="https://example.test/").header(
    "Content-Type", "application/json",
  )
  let accepted = { ..post, body: Bytes::make(32768, b'x'), }
  assert_true(https2_request_shape(accepted) is (Post, Some(_), None))
  for
    rejected in [
      { ..post, body: Bytes::make(32769, b'x'), },
      post.header("content-type", "text/plain"),
      { ..post, headers: [], },
    ] {
    let blocked = try {
      ignore(https2_request_shape(rejected))
      false
    } catch {
      ClientError::Io(_) => true
      _ => false
    }
    assert_true(blocked)
  }
}

///|
async test "resolved-origin HTTPS HTTP/2 rejects zero or out-of-range ports before DNS" {
  for port in [0, 65536] {
    let rejected = try {
      ignore(
        Client::new().send_https2(
          Request::new(verb="GET", url="https://localhost:\{port}/catalog"),
        ),
      )
      false
    } catch {
      ClientError::BadUrl("HTTPS HTTP/2 requires a port between 1 and 65535") =>
        true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "HTTPS HTTP/2 permits one bounded Accept field for GET and HEAD only" {
  for verb in ["GET", "HEAD"] {
    let request = Request::new(verb~, url="https://catalog.example/")
    let accept = request.header("aCcEpT", "text/plain")
    assert_true(https2_request_shape(accept) is (_, None, Some("text/plain")))
    for
      rejected in [
        accept.header("accept", "application/json"),
        request.header("accept", " text/plain"),
        request.header("accept", "text/plain\n"),
        request.header("cookie", "theme=light"),
      ] {
      let result = Ok(https2_request_shape(rejected)) catch { _ => Err(()) }
      assert_true(result is Err(_))
    }
  }
}

///|
test "HTTPS HTTP/2 POST allows Accept alongside Content-Type in either order" {
  let request = Request::new(verb="POST", url="https://catalog.example/")
  let accept = request.header("Accept", "application/json")
  let body_type = request.header("Content-Type", "application/json")
  for
    candidate in [
      accept.header("Content-Type", "application/json"),
      body_type.header("Accept", "application/json"),
    ] {
    assert_true(
      https2_request_shape(candidate)
      is (Post, Some(_), Some("application/json")),
    )
  }
  for
    candidate in [
      accept,
      accept.header("Accept", "text/plain"),
      body_type.header("Cookie", "theme=light"),
    ] {
    let result = Ok(https2_request_shape(candidate)) catch { _ => Err(()) }
    assert_true(result is Err(_))
  }
}

///|
async test "verified TLS dispatch reports the protocol on its owned handle" {
  guard @env.get_env_var("SHANHAI_TLS_ALPN_PORT") is Some(port) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_ALPN") is Some(expected) else {
    return
  }
  if expected == "h2" && @env.get_env_var("SHANHAI_TLS_CN_ONLY") is Some("1") {
    let client = Client::new().tls_root(ca).timeout_ms(3000)
    defer client.close()
    let rejected = try {
      ignore(
        client.send(
          Request::new(verb="GET", url="https://localhost:" + port + "/catalog"),
        ),
      )
      false
    } catch {
      ClientError::Connect(_) => true
      _ => false
    }
    assert_true(rejected)
    assert_eq(client.pool_size(), 0)
    return
  }
  if @env.get_env_var("SHANHAI_TLS_DELAY") is Some("1") {
    let client = Client::new().tls_root(ca).timeout_ms(700)
    defer client.close()
    let timed_out = try {
      ignore(
        client.send(
          Request::new(verb="GET", url="https://localhost:" + port + "/catalog"),
        ),
      )
      false
    } catch {
      ClientError::Timeout => true
      _ => false
    }
    assert_true(timed_out)
    assert_eq(client.pool_size(), 0)
    return
  }
  if @env.get_env_var("SHANHAI_TLS_RAW_EOF") is Some("1") {
    let client = Client::new().tls_root(ca).timeout_ms(3000)
    defer client.close()
    let response = client.send(
      Request::new(verb="GET", url="https://localhost:" + port + "/catalog"),
    )
    assert_eq(response.body, b"books")
    assert_eq(client.pool_size(), 0)
    return
  }
  if expected == "http/1.1" &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_POST") is Some("1") {
    let client = Client::new().tls_root(ca).timeout_ms(3000)
    let proxied = @env.get_env_var("SHANHAI_H2_TLS_PROOF_PROXY") is Some("1")
    let client = if proxied {
      client.https_connect_proxy(
        HttpForwardProxy::parse("http://127.0.0.1:" + port),
      )
    } else {
      client
    }
    defer client.close()
    let origin = if proxied {
      "https://localhost"
    } else {
      "https://localhost:" + port
    }
    let large = @env.get_env_var("SHANHAI_H2_TLS_PROOF_LARGE_POST") is Some("1")
    let body = if large {
      b"catalog:" + Bytes::make(20468, b'x') + b"done"
    } else {
      b"{\"book\":7}"
    }
    let request = Request::new(verb="POST", url=origin + "/catalog")
      .header(
        "Content-Type",
        if large {
          "application/octet-stream"
        } else {
          "application/json"
        },
      )
      .header("Accept", "application/json, text/plain;q=0.5")
      .body(body)
    if @env.get_env_var("SHANHAI_TLS_CLOSE_POST") is Some("1") {
      let failed = try {
        ignore(client.send(request))
        false
      } catch {
        ClientError::Io(_) => true
        _ => false
      }
      assert_true(failed)
      assert_eq(client.pool_size(), 0)
      return
    }
    let response = client.send(request)
    assert_eq(response.status, 201)
    assert_eq(response.body, b"saved")
    assert_eq(client.pool_size(), if proxied { 0 } else { 1 })
    return
  }
  if expected == "http/1.1" &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_PROXY") is Some("1") {
    let proxy = HttpForwardProxy::parse("http://127.0.0.1:" + port)
    let client = Client::new()
      .tls_root(ca)
      .timeout_ms(3000)
      .https_connect_proxy(proxy)
    defer client.close()
    let response = client.send(
      Request::new(verb="GET", url="https://localhost/catalog"),
    )
    assert_eq(response.status, 200)
    assert_eq(response.body, b"books")
    assert_eq(client.pool_size(), 0)
    return
  }
  if expected != "h2" {
    let client = Client::new().tls_root(ca).timeout_ms(3000)
    defer client.close()
    for _ in 0..<2 {
      let response = client.send(
        Request::new(verb="GET", url="https://localhost:" + port + "/catalog"),
      )
      assert_eq(response.body, b"books")
      assert_eq(client.pool_size(), 1)
    }
    assert_eq(client.cookie_header("localhost", "https"), Some("theme=light"))
    return
  }
  @async.with_timeout(3000, () => {
    let tcp = @server.TcpTransport::connect_numeric(
      "127.0.0.1:" + port,
      timeout_ms=1000,
    )
    let lease = HttpsClientLease::open(tcp, "localhost", ca)
    defer lease.close()
    assert_eq(lease.protocol is H2, expected == "h2")
    if expected != "h2" {
      let headers = @http.Headers::new()
      headers.add("Host", "localhost")
      for _ in 0..<2 {
        let (response, reusable) = https_client_h1_exchange(
          @http.Get,
          Url::parse("https://localhost/catalog"),
          headers,
          bytes => lease.write(bytes),
          limit => lease.read(limit),
          5,
        )
        assert_eq(response.body, b"books")
        assert_eq(response.head.headers.get("set-cookie"), Some("theme=light"))
        assert_true(reusable)
      }
    }
  })
}

///|
async test "verified HTTPS2 buffered receive renews credit beyond the original window" {
  guard @env.get_env_var("SHANHAI_H2_CREDIT_PORT") is Some(port) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) else {
    return
  }
  let short = @env.get_env_var("SHANHAI_H2_CREDIT_SHORT") is Some("1")
  let size = if short { 69999 } else { 2200000 }
  let client = Client::new()
    .tls_root(ca)
    .timeout_ms(4000)
    .max_body_bytes(size.to_int64())
  defer client.close()
  if short {
    let rejected = try {
      ignore(
        client.send(
          Request::new(
            verb="GET",
            url="https://localhost:" + port + "/assets/catalog.txt",
          ),
        ),
      )
      false
    } catch {
      ClientError::BodyTooLarge(69999L) => true
      _ => false
    }
    assert_true(rejected)
    return
  }
  let response = client.send(
    Request::new(
      verb="GET",
      url="https://localhost:" + port + "/assets/catalog.txt",
    ),
  )
  assert_eq(response.status, 200)
  assert_true(
    response.body == b"catalog:" + Bytes::make(size - 12, b'x') + b"end\n",
  )
}
