///|
async test "legacy EOF catalog response retires before ordinary POST" {
  guard @env.get_env_var("SHANHAI_EOF_POOL_ORIGIN") is Some(origin) else {
    return
  }
  let client = Client::new().timeout_ms(3000)
  defer client.close()
  let report = client.send(
    Request::new(verb="GET", url=origin + "/catalog/snapshot"),
  )
  assert_eq(report.status, 200)
  assert_eq(report.body, b"books")
  for name in ["connection", "content-length", "transfer-encoding"] {
    assert_eq(report.header(name), None)
  }
  let previous = report.header("x-fixture-connection").unwrap()
  let idle_after_eof = client.pool_size()
  println(
    "completed close-delimited read, idle pool size " +
    idle_after_eof.to_string(),
  )
  // The next request is deliberately a normal non-idempotent update.
  let saved = client.send(
    Request::new(verb="POST", url=origin + "/catalog/save")
    .header("Content-Type", "application/x-www-form-urlencoded")
    .header("Content-Length", "9")
    .body(b"title=Oak"),
  )
  assert_eq(saved.status, 200)
  assert_eq(saved.body, b"title=Oak")
  assert_eq(idle_after_eof, 0)
  let current = saved.header("x-fixture-connection").unwrap()
  assert_true(previous != current)

  // Persistent HTTP/1.1 HEAD, 204 and 304 have no body despite omitted length.
  // They must not turn into EOF-delimited exchanges or retire the useful socket.
  for
    (request, status) in [
      (Request::new(verb="HEAD", url=origin + "/catalog/metadata"), 200),
      (Request::new(verb="GET", url=origin + "/catalog/status"), 204),
      (
        Request::new(verb="GET", url=origin + "/catalog/cache").header(
          "If-None-Match", "\"v1\"",
        ),
        304,
      ),
    ] {
    let response = client.send(request)
    assert_eq(response.status, status)
    assert_eq(response.body, b"")
    assert_eq(response.header("content-length"), None)
    assert_eq(response.header("transfer-encoding"), None)
    assert_eq(response.header("x-fixture-connection"), Some(current))
    assert_eq(client.pool_size(), 1)
  }
  let chunked = client.send(
    Request::new(verb="GET", url=origin + "/catalog/readback"),
  )
  assert_eq(chunked.status, 200)
  assert_eq(chunked.body, b"title=Oak")
  assert_eq(chunked.header("transfer-encoding"), Some("chunked"))
  assert_eq(chunked.header("x-fixture-connection"), Some(current))
  let last = client.send(
    Request::new(verb="GET", url=origin + "/catalog/final"),
  )
  assert_eq(last.status, 200)
  assert_eq(last.body, b"done")
  assert_eq(last.header("x-fixture-connection"), Some(current))
  assert_eq(client.pool_size(), 1)
}
