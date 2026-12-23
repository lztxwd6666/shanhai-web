///|
async test "verified streaming POST exchange owns both phases of a finite report" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(h1_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(h2_origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  for (origin, protocol) in [(h1_origin, "http/1.1"), (h2_origin, "h2")] {
    let client = Client::new()
      .tls_root(ca)
      .timeout_ms(5000)
      .max_body_bytes(20480L)
    let control = Client::new().tls_root(ca).timeout_ms(4000)
    defer client.close()
    defer control.close()
    let url = origin + "/exchange-report"
    let body = @buffer.Buffer()
    let mut heads = 0
    let mut produced = 0
    let mut released = false
    let received = client.exchange_stream(
      Request::new(verb="POST", url~).header("Accept", "text/csv"),
      content_type="text/plain",
      content_length=12L,
      next_chunk=() => {
        produced += 1
        match produced {
          1 => Some(b"first ")
          2 => {
            let first = control.send(
              Request::new(verb="GET", url=url + "/first"),
            )
            assert_eq(first.status, 200)
            assert_eq(first.body, b"first request piece received")
            Some(b"second")
          }
          _ => fail("producer called after its declared length")
        }
      },
      on_head=head => {
        heads += 1
        assert_eq(produced, 2)
        assert_eq(head.status, 200)
        assert_eq(head.url, url)
        assert_true(head.headers.contains(("content-type", "text/csv")))
        assert_true(head.headers.contains(("x-fixture-protocol", protocol)))
        assert_true(head.headers.contains(("x-fixture-request-count", "1")))
      },
      on_chunk=part => {
        assert_eq(heads, 1)
        assert_true(part.length() > 0 && part.length() <= 8192)
        body.write_bytesview(part)
        if !released && body.length() >= 10240 {
          assert_eq(body.to_bytes(), Bytes::make(10240, b'a'))
          let receipt = control.send(
            Request::new(verb="GET", url=url + "/release"),
          )
          assert_eq(receipt.status, 200)
          assert_eq(receipt.body, b"first response piece received")
          released = true
        }
      },
    )
    assert_eq(received.status, 200)
    assert_eq(heads, 1)
    assert_eq(produced, 2)
    assert_true(released)
    assert_eq(
      body.to_bytes(),
      Bytes::make(10240, b'a') + Bytes::make(10240, b'b'),
    )
    assert_eq(client.pool_size(), 0)
    println(
      "streaming report exchange " +
      protocol +
      ": one POST, early upload and response, exact 20 KiB",
    )
  }
}
