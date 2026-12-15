///|
/// Compare what the driver negotiated with the transport reported by this
/// exact backend. These tests also work when the local server supports TLS.
async test "ssl_mode=Prefer agrees with the backend's actual transport" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let rows = conn.query(
    "SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()",
  )
  let expected = if conn.tls is Some(_) { "t" } else { "f" }
  assert_eq(rows, [[Some(expected)]])
}

///|
async test "ssl_mode=Require either encrypts or reports an explicit refusal" {
  guard local_pg() is Some(probe) else { return }
  let supported = probe.tls is Some(_)
  probe.close()
  let negotiated = try {
    let conn = pg_connect(Require)
    defer conn.close()
    assert_true(conn.tls is Some(_))
    true
  } catch {
    PgError::Io("server refused TLS") => false
    e => raise e
  }
  assert_eq(negotiated, supported)
}

///|
async test "ssl_mode=Disable connects without negotiating" {
  guard local_pg(ssl_mode=Disable) is Some(conn) else { return }
  defer conn.close()
  assert_true(conn.tls is None)
  assert_eq(conn.query("SELECT 1"), [[Some("1")]])
}
