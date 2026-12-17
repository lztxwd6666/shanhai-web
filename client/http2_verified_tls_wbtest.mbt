///|
async test "Client opt-in verified HTTPS HTTP/2 interoperates with Node" {
  guard @env.get_env_var("SHANHAI_H2_TLS_PROOF_PORT") is Some(raw) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  let post = @env.get_env_var("SHANHAI_H2_TLS_PROOF_POST") is Some("1")
  let head = @env.get_env_var("SHANHAI_H2_TLS_PROOF_HEAD") is Some("1")
  assert_false(post && head)
  let client = Client::new()
    .timeout_ms(4000)
    .max_body_bytes(if head { 0L } else { 5L })
  let trusted = if ca.is_empty() { client } else { client.tls_root(ca) }
  let request = if post {
    {
      verb: "POST",
      url: "https://localhost/catalog",
      headers: [("Content-Type", "application/json")],
      body: b"{\"book\":7}",
    }
  } else {
    Request::new(
      verb=if head { "HEAD" } else { "GET" },
      url="https://localhost/catalog",
    )
  }
  let result = trusted.send_https2_once(
    request,
    peer="127.0.0.1:\{port}",
    http_connect=@env.get_env_var("SHANHAI_H2_TLS_PROOF_PROXY") is Some("1"),
  )
  assert_eq(result.status, if post { 201 } else { 200 })
  if head {
    assert_eq(result.header("content-length"), Some("42"))
    assert_eq(result.body, b"")
  } else {
    assert_eq(result.body, if post { b"saved" } else { b"books" })
  }
}

///|
async test "one-shot HTTPS HTTP/2 rejects unsupported options before acquiring a peer" {
  let headers = Request::new(verb="GET", url="https://example.test/").header(
    "accept", "text/plain",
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
test "HTTPS HTTP/2 POST requires a single Content-Type and one-frame body" {
  let post = Request::new(verb="POST", url="https://example.test/").header(
    "Content-Type", "application/json",
  )
  let accepted = { ..post, body: Bytes::make(16384, b'x'), }
  assert_true(https2_request_shape(accepted) is (Post, Some(_)))
  for
    rejected in [
      { ..post, body: Bytes::make(16385, b'x'), },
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
