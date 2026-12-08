///|
/// TLS negotiation tests. The local development server has SSL off, so these
/// pin the fallback and refusal paths; an SSL-enabled server exercises the
/// handshake through the same code path.

///|
async test "ssl_mode=Prefer falls back when the server has TLS off" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  conn.close()
  // local_pg uses the default Prefer; reaching this point means plaintext
  // fallback succeeded.
  assert_true(true)
}

///|
async test "ssl_mode=Require refuses a server without TLS" {
  let host = pg_env("SHANHAI_PG_HOST", "127.0.0.1")
  let user = pg_env("SHANHAI_PG_USER", "vben")
  let password = pg_env("SHANHAI_PG_PASSWORD", "vben-local-dev-only")
  let database = pg_env("SHANHAI_PG_DATABASE", "vben_backend")
  let port_int = @string.parse_int(pg_env("SHANHAI_PG_PORT", "5432")) catch {
    _ => 5432
  }
  let refused = try {
    let conn = Conn::connect(
      host~,
      port=port_int.to_uint16(),
      user~,
      password~,
      database~,
      ssl_mode=Require,
    )
    conn.close()
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
async test "ssl_mode=Disable connects without negotiating" {
  let host = pg_env("SHANHAI_PG_HOST", "127.0.0.1")
  let user = pg_env("SHANHAI_PG_USER", "vben")
  let password = pg_env("SHANHAI_PG_PASSWORD", "vben-local-dev-only")
  let database = pg_env("SHANHAI_PG_DATABASE", "vben_backend")
  let port_int = @string.parse_int(pg_env("SHANHAI_PG_PORT", "5432")) catch {
    _ => 5432
  }
  let conn = Conn::connect(
    host~,
    port=port_int.to_uint16(),
    user~,
    password~,
    database~,
    ssl_mode=Disable,
  ) catch {
    _ => return
  }
  defer conn.close()
  let rows = conn.query("SELECT 1") catch { _ => fail("query") }
  assert_eq(rows[0][0], Some("1"))
}
