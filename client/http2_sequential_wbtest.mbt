///|
async test "held sequential verified HTTP2 uses same session for two large GETs and HEAD" {
  guard @env.get_env_var("SHANHAI_H2_REUSE_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_REUSE_OTHER_URL") is Some(other_url) &&
    @env.get_env_var("SHANHAI_H2_REUSE_CA") is Some(ca) else {
    return
  }
  let client = Client::new()
  defer client.close()
  if @env.get_env_var("SHANHAI_H2_SHORT") is Some("1") {
    ignore(client.send(Request::new(verb="HEAD", url=url + "/idle")))
    @async.sleep(100)
    assert_eq(client.pool_size(), 1)
    let expired = client.timeout_ms(600)
    let fresh = Client::new().timeout_ms(600)
    defer fresh.close()
    for (label, contender) in [("idle-close", expired), ("fresh", fresh)] {
      let start = @async.now()
      let outcome = try {
        let response = contender.send(
          Request::new(verb="HEAD", url=url + "/large"),
        )
        response.status.to_string()
      } catch {
        ClientError::Timeout => "timeout"
        _ => "other error"
      }
      println("\{label} \{@async.now() - start}ms \{outcome}")
    }
    return
  }
  let first = client.send(Request::new(verb="GET", url=url + "/large"))
  assert_eq(first.status, 200)
  assert_eq(first.body, Bytes::make(2200000, b'x'))
  assert_eq(first.header("x-catalog-edition"), Some("nightly"))
  assert_eq(client.pool_size(), 1)
  let second_body = client.send(Request::new(verb="GET", url=url + "/large"))
  assert_eq(second_body.status, 200)
  assert_eq(second_body.body, Bytes::make(2200000, b'x'))
  assert_eq(second_body.header("x-catalog-edition"), Some("nightly"))
  assert_eq(client.pool_size(), 1)
  let second = client.send(Request::new(verb="HEAD", url=url + "/large"))
  assert_eq(second.status, 200)
  assert_eq(second.body, b"")
  assert_eq(second.header("content-length"), Some("2200000"))
  assert_eq(second.header("x-catalog-edition"), Some("nightly"))
  assert_eq(client.pool_size(), 1)
  let changed_trust = client.tls_root(ca)
  let third = changed_trust.send(Request::new(verb="HEAD", url=url + "/large"))
  assert_eq(third.status, 200)
  let other = client.send(Request::new(verb="HEAD", url=other_url + "/large"))
  assert_eq(other.status, 200)
  let short = client.timeout_ms(2500)
  let short_response = short.send(
    Request::new(verb="HEAD", url=other_url + "/large"),
  )
  assert_eq(short_response.status, 200)
  assert_eq(client.pool_size(), 2)
  let draining = client.send(Request::new(verb="HEAD", url=url + "/drain"))
  assert_eq(draining.status, 200)
  let after = client.send(Request::new(verb="HEAD", url=url + "/large"))
  assert_eq(after.status, 200)
  let cancelled = try {
    @async.with_timeout(120, () => {
      ignore(client.send(Request::new(verb="GET", url=url + "/wait")))
    })
    false
  } catch {
    _ => true
  }
  assert_true(cancelled)
  assert_eq(client.pool_size(), 1) // Only the second origin's idle lease.
  let idle = client.send(Request::new(verb="HEAD", url=url + "/idle"))
  assert_eq(idle.status, 200)
  @async.sleep(100)
  assert_eq(client.pool_size(), 2)
  let after_idle = client
    .timeout_ms(3000)
    .send(Request::new(verb="HEAD", url=url + "/large"))
  assert_eq(after_idle.status, 200)
  let clone = client.timeout_ms(1200)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      // Wait until the active request borrowed its lease before closing.
      for _ in 0..<100 {
        if client.h2_idle.get(origin_of(Url::parse(url))) is None {
          break
        }
        @async.sleep(1)
      }
      clone.close()
    })
    let completed = client.send(
      Request::new(verb="HEAD", url=url + "/complete"),
    )
    assert_eq(completed.status, 200)
  })
  assert_eq(client.pool_size(), 0)
  let assigned = client.send(
    Request::new(verb="HEAD", url=url + "/assign-cookie"),
  )
  assert_eq(assigned.status, 200)
  assert_eq(
    assigned.header("set-cookie"),
    Some("catalog=summer; Secure; Path=/"),
  )
  assert_eq(client.pool_size(), 0)
  let assigned_again = client.send(
    Request::new(verb="HEAD", url=url + "/with-cookie"),
  )
  assert_eq(assigned_again.status, 200)
  assert_eq(client.pool_size(), 0)
}
