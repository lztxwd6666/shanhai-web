///|
test "checked Redis invalidation uses the existing versioned key namespace" {
  let versioned_prefix = redis_cache_namespace("orders")
  let key = redis_cache_key(versioned_prefix, "recent")
  let bytes = redis_cache_delete_command(key).encode()
  assert_eq(bytes, b"*2\r\n$3\r\nDEL\r\n$16\r\norders:v1:recent\r\n")
}

///|
test "checked Redis invalidation distinguishes absent and removed keys" {
  assert_false(check_redis_cache_delete_reply(@redis.Reply::Integer(0L)))
  assert_true(check_redis_cache_delete_reply(@redis.Reply::Integer(1L)))
}

///|
test "checked Redis invalidation does not convert unexpected replies to success" {
  for
    reply in [
      @redis.Reply::Simple("OK"),
      @redis.Reply::Nil,
      @redis.Reply::Integer(-1L),
      @redis.Reply::Integer(2L),
    ] {
    let refused = try check_redis_cache_delete_reply(reply) catch {
      @redis.RedisError::Protocol(_) => true
      error => raise error
    } noraise {
      _ => false
    }
    assert_true(refused)
  }
}
