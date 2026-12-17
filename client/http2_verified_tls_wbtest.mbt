///|
async test "Client opt-in verified HTTPS HTTP/2 interoperates with Node" {
  guard @env.get_env_var("SHANHAI_H2_TLS_PROOF_PORT") is Some(raw) &&
    @env.get_env_var("SHANHAI_H2_TLS_PROOF_CA") is Some(ca) else {
    return
  }
  let port = @string.parse_int(raw)
  assert_true(port > 0 && port <= 65535)
  let client = Client::new().timeout_ms(4000).max_body_bytes(5L)
  let trusted = if ca.is_empty() { client } else { client.tls_root(ca) }
  let result = trusted.send_https2_once(
    Request::new(verb="GET", url="https://localhost/catalog"),
    peer="127.0.0.1:\{port}",
  )
  assert_eq(result.status, 200)
  assert_eq(result.body, b"books")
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
