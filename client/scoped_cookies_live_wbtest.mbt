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
