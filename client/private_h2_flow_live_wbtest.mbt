///|
async test "default unpooled HTTP2 buffered write uses peer flow credit" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = {
    ..Client::new().tls_root(ca).timeout_ms(5000),
    max_idle_per_host: 0,
  }
  defer client.close()
  let url = origin + "/private-flow-report"
  let parsed = Url::parse(url)
  client.store_cookie(parsed.host, "theme=light")
  let body = @utf8.encode("{\"report\":\"" + "r".repeat(8179) + "\"}")
  assert_eq(body.length(), 8192)
  let result = client.send(
    Request::new(verb="POST", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(body),
  )
  assert_eq(result.status, 201)
  assert_eq(result.body, b"accepted exact 8192-byte report")
  assert_eq(result.header("x-fixture-report-count"), Some("1"))
  assert_eq(client.request_cookie_header(parsed), Some("theme=dark"))
  assert_eq(client.pool_size(), 0)
  println(
    "direct verified HTTP/2: exact 8192-byte POST via 4096-byte peer credit, pool empty",
  )
}

///|
async test "default CONNECT HTTP2 buffered write uses origin flow credit" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_H2") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
    .tls_root(ca)
    .https_connect_proxy(HttpForwardProxy::parse(proxy))
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer client.close()
  let url = origin + "/tunnel-flow-report"
  let body = @utf8.encode("{\"report\":\"" + "r".repeat(8179) + "\"}")
  assert_eq(body.length(), 8192)
  let result = client.send(
    Request::new(verb="POST", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(body),
  )
  assert_eq(result.status, 201)
  assert_eq(result.body, b"accepted exact CONNECT 8192-byte report")
  assert_eq(result.header("x-fixture-report-count"), Some("1"))
  assert_eq(result.header("x-fixture-initial-window"), Some("4096"))
  guard result.header("x-fixture-tunnel") is Some(tunnel) &&
    result.header("x-fixture-accepted-tunnels") is Some(accepted) else {
    fail("missing authenticated CONNECT fixture observation")
  }
  assert_eq(client.pool_size(), 0)
  println(
    "CONNECT verified HTTP/2: exact 8192-byte POST via 4096-byte origin credit, pool empty; tunnel " +
    tunnel +
    ", total accepted " +
    accepted,
  )
}

///|
async fn verify_extended_preference_report(
  origin : String,
  ca : String,
  protocol : String,
) -> Unit {
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  let url = origin + "/extended-preferences/report"
  let parsed = Url::parse(url)
  let columns = "columns=" + "c".repeat(2050)
  let filters = "filters=" + "f".repeat(2050)
  // The existing public legacy map may contain multiple bounded preferences.
  client.cookies[parsed.host] = [columns, filters, "theme=light"]
  let jar = client.request_cookie_header(parsed)
  assert_true(jar is Some(value) && value.length() > 4096)
  assert_false(mux_cookie_eligible(jar))
  let body = @utf8.encode("{\"report\":\"" + "r".repeat(8179) + "\"}")
  assert_eq(body.length(), 8192)
  let written = client.send(
    Request::new(verb="POST", url~)
    .header("Content-Type", "application/json")
    .header("Accept", "text/plain")
    .body(body),
  )
  assert_eq(written.status, 201)
  assert_eq(written.body, b"accepted exact 8192-byte report")
  assert_eq(written.header("x-fixture-report-count"), Some("1"))
  assert_eq(written.header("x-fixture-protocol"), Some(protocol))
  assert_eq(
    client.request_cookie_header(parsed),
    Some(columns + "; " + filters + "; theme=dark"),
  )
  if protocol == "h2" {
    assert_eq(written.header("x-fixture-initial-window"), Some("4096"))
    assert_eq(client.pool_size(), 0)
  } else {
    assert_eq(client.pool_size(), 1)
  }
  let readback = client.send(Request::new(verb="GET", url~))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"report saved with dark theme")
  assert_eq(readback.header("x-fixture-protocol"), Some(protocol))
  guard written.header("x-fixture-connection") is Some(first) &&
    readback.header("x-fixture-connection") is Some(second) else {
    fail("expected connection observations")
  }
  if protocol == "h2" {
    assert_true(first != second)
    assert_eq(client.pool_size(), 0)
  } else {
    assert_eq(first, second)
    assert_eq(client.pool_size(), 1)
  }
  println(
    protocol +
    ": exact long-jar report and dark theme readback, expected connection ownership",
  )
}

///|
async test "default extended preferences buffered report uses private HTTP2 flow credit" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_extended_preference_report(origin, ca, "h2")
}

///|
async test "default extended preferences buffered report reuses HTTP1 connection" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_extended_preference_report(origin, ca, "http/1.1")
}

///|
test "private fallback buffered writes retain serial peer head and slot bounds" {
  let origin = Url::parse("https://localhost/extended-preferences/report")
  let upload = Some((Bytes::make(8192, b'r'), "application/octet-stream"))
  let fields = [
    ("cookie", "columns=" + "c".repeat(2050) + "; filters=" + "f".repeat(2050)),
  ]
  let peer = @http2.ClientPeerSettings::new().apply([
    { id: @http2.setting_initial_window_size(), value: 4096, },
    { id: @http2.setting_max_header_list_size(), value: 8192, },
  ])
  validate_private_serial_h2_head(
    peer,
    origin,
    @http.Post,
    upload,
    None,
    fields,
  )
  let compact = peer.apply([
    { id: @http2.setting_max_header_list_size(), value: 4096, },
  ])
  let no_slot = peer.apply([
    { id: @http2.setting_max_concurrent_streams(), value: 0, },
  ])
  for restricted in [compact, no_slot] {
    let outcome = Ok(
      validate_private_serial_h2_head(
        restricted,
        origin,
        @http.Post,
        upload,
        None,
        fields,
      ),
    ) catch {
      err => Err(err)
    }
    assert_true(outcome is Err(ClientError::Io(_)))
  }
}
