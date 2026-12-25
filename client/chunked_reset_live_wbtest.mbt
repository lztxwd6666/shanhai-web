///|
async fn verify_chunked_reset_form(
  client : Client,
  origin : String,
  streamed : Bool,
) -> Unit {
  let url = origin +
    (if streamed { "/reset-form/streamed" } else { "/reset-form/buffered" })
  let warm = client.send(Request::new(verb="GET", url~))
  assert_eq(warm.status, 200)
  assert_eq(warm.body, b"unsaved")
  let connection = warm.header("x-fixture-connection").unwrap()
  let request = Request::new(verb="POST", url~)
  let content_type = "application/x-www-form-urlencoded"
  let bounded = client.max_body_bytes(0L)
  let saved = if streamed {
    let mut pulls = 0
    let response = bounded.send_stream(
      request,
      content_type~,
      content_length=9L,
      next_chunk=() => {
        pulls += 1
        if pulls == 1 {
          Some(b"title=")
        } else {
          assert_eq(pulls, 2)
          Some(b"Oak")
        }
      },
    )
    assert_eq(pulls, 2)
    response
  } else {
    bounded.send(
      request.header("Content-Type", content_type).body(b"title=Oak"),
    )
  }
  assert_eq(saved.status, 205)
  assert_eq(saved.body, b"")
  assert_eq(saved.header("transfer-encoding"), Some("chunked"))
  assert_eq(saved.header("x-fixture-connection"), Some(connection))
  let readback = client.send(Request::new(verb="GET", url~))
  assert_eq(readback.status, 200)
  assert_eq(readback.body, b"title=Oak")
  assert_eq(readback.header("x-fixture-connection"), Some(connection))
}

///|
async test "chunked 205 form reset keeps buffered HTTPS HTTP1 reusable" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  verify_chunked_reset_form(client, origin, false)
}

///|
async test "chunked 205 form reset keeps streamed HTTPS HTTP1 reusable" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  verify_chunked_reset_form(client, origin, true)
}
