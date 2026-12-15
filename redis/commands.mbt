///|
/// The commands a cache and a session store actually use.
///
/// A thin typed layer over `Conn::call`: each function names a command, so a
/// typo is a compile error rather than a runtime `-ERR unknown command`.
///
/// Deliberately not exhaustive. `call(Command::new([...]))` covers everything
/// else, and an exhaustive wrapper would be a maintenance burden with no gain.
pub async fn get(conn : Conn, key : String) -> String? raise RedisError {
  match conn.call(Command::new(["GET", key])) {
    Reply::Bulk(b) => Some(@utf8.decode_lossy(b))
    _ => None
  }
}

///|
/// `SET key value`, optionally with an expiry in seconds.
pub async fn set(
  conn : Conn,
  key : String,
  value : String,
  ex? : Int64,
) -> Unit raise RedisError {
  // `Command::new` takes StringViews; a runtime-built argument list has to go
  // through the byte form.
  let args : Array[Bytes] = if ex is Some(seconds) {
    [
      @utf8.encode("SET"),
      @utf8.encode(key),
      @utf8.encode(value),
      @utf8.encode("EX"),
      @utf8.encode(seconds.to_string()),
    ]
  } else {
    [@utf8.encode("SET"), @utf8.encode(key), @utf8.encode(value)]
  }
  conn.exec(Command::from_bytes(args))
}

///|
/// `SET key value NX PX ms` — the primitive a distributed lock is built on.
///
/// Returns `true` when the key was set, `false` when it already existed.
pub async fn set_nx_px(
  conn : Conn,
  key : String,
  value : String,
  px : Int64,
) -> Bool raise RedisError {
  match
    conn.call(Command::new(["SET", key, value, "NX", "PX", px.to_string()])) {
    Reply::Simple(_) => true
    Reply::Nil => false
    _ => false
  }
}

///|
/// Delete the given keys and return how many existed and were removed.
/// An empty list returns zero without sending a command.
pub async fn del(conn : Conn, keys : Array[String]) -> Int64 raise RedisError {
  if keys.is_empty() {
    return 0L
  }
  let args : Array[Bytes] = [@utf8.encode("DEL")]
  for k in keys {
    args.push(@utf8.encode(k))
  }
  match conn.call(Command::from_bytes(args)) {
    reply => reply.as_int().unwrap_or(0L)
  }
}

///|
pub async fn exists(conn : Conn, key : String) -> Bool raise RedisError {
  match conn.call(Command::new(["EXISTS", key])) {
    reply => reply.as_int().unwrap_or(0L) > 0L
  }
}

///|
/// `INCR` by one; returns the new value.
pub async fn incr(conn : Conn, key : String) -> Int64 raise RedisError {
  match conn.call(Command::new(["INCR", key])) {
    reply => reply.as_int().unwrap_or(0L)
  }
}

///|
/// `EXPIRE key seconds`; `true` when the key existed.
pub async fn expire(
  conn : Conn,
  key : String,
  seconds : Int64,
) -> Bool raise RedisError {
  match conn.call(Command::new(["EXPIRE", key, seconds.to_string()])) {
    reply => reply.as_int().unwrap_or(0L) > 0L
  }
}

///|
/// `TTL key` in seconds: `-1` no expiry, `-2` missing.
pub async fn ttl(conn : Conn, key : String) -> Int64 raise RedisError {
  match conn.call(Command::new(["TTL", key])) {
    reply => reply.as_int().unwrap_or(-2L)
  }
}

///|
/// `HSET key field value`.
pub async fn hset(
  conn : Conn,
  key : String,
  field : String,
  value : String,
) -> Unit raise RedisError {
  conn.exec(Command::new(["HSET", key, field, value]))
}

///|
/// `HGET key field`.
pub async fn hget(
  conn : Conn,
  key : String,
  field : String,
) -> String? raise RedisError {
  match conn.call(Command::new(["HGET", key, field])) {
    Reply::Bulk(b) => Some(@utf8.decode_lossy(b))
    _ => None
  }
}

///|
/// `HGETALL key` as ordered field/value pairs.
pub async fn hgetall(
  conn : Conn,
  key : String,
) -> Array[(String, String)] raise RedisError {
  let items = conn.call(Command::new(["HGETALL", key])).as_array()
  let out = []
  let mut i = 0
  while i + 1 < items.length() {
    out.push(
      (
        items[i].as_string().unwrap_or(""),
        items[i + 1].as_string().unwrap_or(""),
      ),
    )
    i = i + 2
  }
  out
}

///|
/// `PING`, for a health check.
pub async fn ping(conn : Conn) -> Bool raise RedisError {
  match conn.call(Command::new(["PING"])) {
    Reply::Simple(s) => s == "PONG"
    _ => false
  }
}

///|
async test "cache commands against a real server" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let key = "shanhai:cmd:test"
  ignore(del(conn, [key]) catch { _ => 0L })
  set(conn, key, "v", ex=60L) catch {
    _ => fail("set")
  }
  assert_eq(get(conn, key) catch { _ => fail("get") }, Some("v"))
  let remaining = ttl(conn, key) catch { _ => fail("ttl") }
  assert_true(remaining > 0L)
  assert_true(exists(conn, key) catch { _ => fail("exists") })
  assert_eq(del(conn, [key]) catch { _ => fail("del") }, 1L)
  assert_eq(get(conn, key) catch { _ => fail("get2") }, None)
}

///|
async test "hash commands" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let key = "shanhai:hash:test"
  ignore(del(conn, [key]) catch { _ => 0L })
  hset(conn, key, "a", "1") catch {
    _ => fail("hset")
  }
  hset(conn, key, "b", "2") catch {
    _ => fail("hset2")
  }
  assert_eq(hget(conn, key, "a") catch { _ => fail("hget") }, Some("1"))
  let all = hgetall(conn, key) catch { _ => fail("hgetall") }
  assert_eq(all.length(), 2)
  ignore(del(conn, [key]) catch { _ => 0L })
}

///|
async test "set nx px is a lock primitive" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let key = "shanhai:lock:test"
  ignore(del(conn, [key]) catch { _ => 0L })
  assert_true(set_nx_px(conn, key, "owner-1", 5000L) catch { _ => fail("nx") })
  assert_false(
    set_nx_px(conn, key, "owner-2", 5000L) catch {
      _ => fail("nx2")
    },
  )
  ignore(del(conn, [key]) catch { _ => 0L })
}
