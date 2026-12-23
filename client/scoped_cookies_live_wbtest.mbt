///|
async test "scoped cookie jar selects and expires ordinary catalog preferences" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(plain) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let cases = [(plain, false, false), (h1, true, false), (h2, true, true)]
  @async.with_task_group(group => {
    for (origin, tls, h2) in cases {
      group.spawn_bg(() => {
        let legacy = Client::new().tls_root(ca).timeout_ms(3000)
        defer legacy.close()
        let host = Url::parse(origin).host
        legacy.cookies[host] = ["manual=kept"]
        let client = legacy.with_scoped_cookies()
        let request = path => Request::new(verb="GET", url=origin + path)
        let seed = client.send(request("/catalog-cookie/setup"))
        assert_eq(seed.body, b"preference saved")
        let nested = client
          .timeout_ms(3500)
          .send(request("/catalog-cookie/reports/setup"))
        assert_eq(nested.body, b"preference saved")
        assert_eq(
          client.send(request("/catalog-cookie/reports/today")).body,
          b"theme=dark; theme=light",
        )
        assert_eq(
          client.send(request("/catalog-cookie/reports-archive")).body,
          b"theme=light",
        )
        assert_eq(client.send(request("/other-cookie")).body, b"(none)")
        assert_eq(legacy.send(request("/other-cookie")).body, b"manual=kept")
        if tls && h2 {
          assert_true(
            client.h2_mux.contains(origin_of(Url::parse(origin)) + "|ca:" + ca),
          )
        }
        assert_eq(
          client.send(request("/catalog-default/setup")).body,
          b"preference saved",
        )
        assert_eq(
          client.send(request("/catalog-default/list")).body,
          b"layout=compact",
        )
        assert_eq(client.send(request("/other-cookie")).body, b"(none)")
        @async.sleep(2150)
        assert_eq(
          client.send(request("/catalog-cookie/reports/today")).body,
          b"theme=light",
        )
        assert_eq(legacy.cookies[host], ["manual=kept"])
      })
    }
  })
}

///|
async test "scoped forward proxy preserves redirect and streaming cookie continuity" {
  guard @env.get_env_var("SHANHAI_PROXY_AUTH_HTTP") is Some(origin) &&
    @env.get_env_var("SHANHAI_PROXY_AUTH_PROXY") is Some(proxy_url) else {
    return
  }
  let proxy = HttpForwardProxy::parse(proxy_url)
  let control = Client::new().timeout_ms(5000)
  defer control.close()
  let legacy = Client::new()
    .http_forward_proxy(proxy)
    .proxy_auth("ada", "s3:cret")
    .timeout_ms(5000)
  defer legacy.close()
  let client = legacy.with_scoped_cookies()
  defer client.close()
  let request = path => {
    Request::new(verb="GET", url=origin + "/scoped-forward/" + path)
  }
  let start = request("catalog/start")
  let readback = request("catalog/readback")
  let initial = client.send(start)
  assert_eq(initial.status, 200)
  assert_eq(initial.url, readback.url)
  assert_eq(initial.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(initial.body, b"theme=light")
  assert_eq(legacy.send(start).body, b"(none)")
  assert_eq(client.send_http_via_proxy(readback, proxy~).body, b"(none)")
  assert_eq(client.send(request("other")).body, b"(none)")
  let mut pulls = 0
  let receipt = client.send_stream(
    Request::new(
      verb="PUT",
      url=origin + "/scoped-forward/catalog/upload?batch=7",
    ).header("Accept", "text/plain"),
    content_type="application/octet-stream",
    next_chunk=() => {
      pulls += 1
      match pulls {
        1 => Some(b"first ")
        2 => {
          let ready = control.send(request("upload-ready"))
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
  let updated = client.send(readback)
  assert_eq(updated.status, 200)
  assert_eq(updated.header("x-proxy-auth-seen"), Some("yes"))
  assert_eq(updated.body, b"theme=dark")
  assert_eq(client.send(request("other")).body, b"(none)")
  assert_eq(legacy.send(readback).body, b"(none)")
}
