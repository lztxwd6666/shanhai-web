///|
async fn verify_default_body_deadline(
  origin : String,
  ca : String,
  protocol : String,
) -> Unit {
  let client = Client::new().tls_root(ca).timeout_ms(4000)
  defer client.close()
  let warm = client.send(Request::new(verb="GET", url=origin + "/catalog/warm"))
  assert_eq(warm.status, 200)
  assert_eq(warm.body, b"ready")
  let connection = warm.header("x-connection-id").unwrap()
  let start = @async.now()
  let timed = Ok(
    client
    .timeout_ms(400)
    .send(Request::new(verb="GET", url=origin + "/catalog/body")),
  ) catch {
    err => Err(err)
  }
  let elapsed = @async.now() - start
  assert_true(timed is Err(Timeout))
  let receipt = client.send(
    Request::new(verb="GET", url=origin + "/catalog/receipt"),
  )
  assert_eq(receipt.status, 200)
  assert_eq(receipt.body, b"deadline receipt")
  let next = receipt.header("x-connection-id").unwrap()
  if protocol == "h2" {
    assert_eq(connection, next)
    assert_eq(receipt.header("x-timeout-result"), Some("cancel"))
  } else {
    assert_true(connection != next)
    assert_eq(receipt.header("x-timeout-result"), Some("socket-close"))
  }
  println(
    protocol +
    " mid-body deadline, configured 400 ms, elapsed " +
    elapsed.to_string() +
    " ms, peer cleanup verified",
  )
}

///|
async test "default HTTPS body deadline leaves a useful recovery receipt" {
  guard @env.get_env_var("SHANHAI_BODY_DEADLINE_H1") is Some(h1) &&
    @env.get_env_var("SHANHAI_BODY_DEADLINE_H2") is Some(h2) &&
    @env.get_env_var("SHANHAI_BODY_DEADLINE_CA") is Some(ca) else {
    return
  }
  verify_default_body_deadline(h1, ca, "http/1.1")
  verify_default_body_deadline(h2, ca, "h2")
}
