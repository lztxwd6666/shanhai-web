///|
async test "consume_sse_once locks its direct plain HTTP/1.1 one-shot boundary" {
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:3128") catch {
    _ => fail("proxy")
  }
  let on_event = async fn(_event : @sse.ReceivedEvent) -> Bool {
    @async.pause()
    true
  }
  let proxied = try {
    ignore(
      Client::new()
      .http_forward_proxy(proxy)
      .consume_sse_once("http://127.0.0.1:1/events", max_bytes=64, on_event~),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message == "SSE does not support a configured proxy"
    _ => false
  }
  assert_true(proxied)
  let secure = try {
    ignore(
      Client::new().consume_sse_once(
        "https://example.test/events",
        max_bytes=64,
        on_event~,
      ),
    )
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(secure)
  let fragment = try {
    ignore(
      Client::new().consume_sse_once(
        "http://example.test/events#frag",
        max_bytes=64,
        on_event~,
      ),
    )
    false
  } catch {
    ClientError::BadUrl(_) => true
    _ => false
  }
  assert_true(fragment)
  let bad_budget = try {
    ignore(
      Client::new().consume_sse_once(
        "http://example.test/events",
        max_bytes=0,
        on_event~,
      ),
    )
    false
  } catch {
    ClientError::Io(message) => message == "invalid SSE exchange limits"
    _ => false
  }
  assert_true(bad_budget)
}

///|
test "SSE bearer precondition rejects plain HTTP and malformed tokens locally" {
  assert_eq(
    sse_bearer_value("https", Some("ordinary.test_1=")),
    Some("Bearer ordinary.test_1="),
  )
  assert_eq(sse_bearer_value("http", None), None)
  let rejected_plain = try {
    ignore(sse_bearer_value("http", Some("fixture")))
    false
  } catch {
    ClientError::Io(message) =>
      message == "SSE bearer authentication requires verified HTTPS"
    _ => false
  }
  assert_true(rejected_plain)
  for invalid in ["", "token with spaces", "a=b", "="] {
    let rejected = try {
      ignore(sse_bearer_value("https", Some(invalid)))
      false
    } catch {
      ClientError::Io(message) => message == "invalid SSE bearer token"
      _ => false
    }
    assert_true(rejected)
  }
}
