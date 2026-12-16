///|
test "checked Redis lookup uses the existing versioned key namespace" {
  let key = redis_cache_key(redis_cache_namespace("orders"), "recent")
  assert_eq(
    redis_cache_get_command(key).encode(),
    b"*2\r\n$3\r\nGET\r\n$16\r\norders:v1:recent\r\n",
  )
}

///|
test "checked Redis lookup preserves arbitrary and empty bytes" {
  assert_eq(
    check_redis_cache_get_reply(@redis.Reply::Bulk(b"\xff\x00")),
    Some(b"\xff\x00"),
  )
  assert_eq(check_redis_cache_get_reply(@redis.Reply::Bulk(b"")), Some(b""))
  assert_eq(check_redis_cache_get_reply(@redis.Reply::Nil), None)
}

///|
test "checked Redis lookup distinguishes a reply error from a miss" {
  for reply in [@redis.Reply::Simple("OK"), @redis.Reply::Integer(0L)] {
    let refused = try check_redis_cache_get_reply(reply) catch {
      @redis.RedisError::Protocol(_) => true
      error => raise error
    } noraise {
      _ => false
    }
    assert_true(refused)
  }
}
