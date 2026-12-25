///|
async fn verify_conditional_catalog_writes(correlated : Bool) -> Unit {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for (origin, protocol) in [(h2_origin, "h2"), (h1_origin, "http/1.1")] {
    let client = Client::new().tls_root(ca).timeout_ms(5000)
    defer client.close()
    for
      (write_verb, path, body) in [
        ("PUT", "put", b"{\"title\":\"Revised\",\"edition\":2}"),
        ("PATCH", "patch", b"{\"title\":\"Revised\"}"),
      ] {
      let id = "catalog-ops.42_A"
      let url = origin +
        "/conditional-catalog/" +
        path +
        (if correlated { "-correlated" } else { "" })
      let first = mux_get(client, url)
      assert_eq(first.status, 200)
      assert_eq(first.body, b"{\"title\":\"Original\",\"edition\":2}")
      guard first.header("etag") is Some(tag) &&
        first.header("x-fixture-connection") is Some(connection) else {
        fail("missing catalog tag or connection")
      }
      assert_eq(tag, "\"edition-2\"")
      let request = Request::new(verb=write_verb, url~)
        .header("If-Match", tag)
        .header("Content-Type", "application/json")
        .body(body)
      let write = client.send(
        if correlated {
          request.header("X-Request-Id", id)
        } else {
          request
        },
      )
      assert_eq(write.status, 200)
      assert_eq(write.header("x-fixture-protocol"), Some(protocol))
      assert_eq(
        write.header("x-request-id"),
        if correlated {
          Some(id)
        } else {
          None
        },
      )
      let last = mux_get(client, url)
      assert_eq(last.header("x-request-id"), None)
      for res in [write, last] {
        assert_eq(res.status, 200)
        assert_eq(res.header("x-fixture-protocol"), Some(protocol))
        assert_eq(res.header("x-fixture-connection"), Some(connection))
        assert_eq(res.header("etag"), Some("\"edition-3\""))
        assert_eq(res.body, b"{\"title\":\"Revised\",\"edition\":2}")
      }
      println(
        "negotiated " +
        protocol +
        " conditional " +
        write_verb +
        (if correlated { " with request ID" } else { "" }) +
        ": exact update and readback on one connection",
      )
    }
  }
}

///|
async test "default conditional catalog writes retain the negotiated connection" {
  verify_conditional_catalog_writes(false)
}

///|
async test "default conditional catalog writes carry one bounded request ID" {
  verify_conditional_catalog_writes(true)
}
