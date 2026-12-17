///|
async test "PostgreSQL SCRAM-PLUS requires verified TLS and completes TLS-bound login" {
  guard @env.get_env_var("SHANHAI_PG_PLUS_CERT") is Some(cert) else { return }
  let conn = Conn::connect(
    host="localhost",
    port=pg_port(),
    user="plus_fixture",
    password="synthetic-fixture",
    database="postgres",
    ssl_mode=VerifyFull,
    root_cert=cert,
    require_channel_binding=true,
  )
  defer conn.close()
  assert_eq(conn.query("SELECT current_user"), [[Some("plus_fixture")]])
}

///|
async test "PostgreSQL channel binding refuses trust authentication on verified TLS" {
  guard @env.get_env_var("SHANHAI_PG_PLUS_CERT") is Some(cert) else { return }
  let refused = try {
    let conn = Conn::connect(
      host="localhost",
      port=pg_port(),
      user="trust_fixture",
      password="",
      database="postgres",
      ssl_mode=VerifyFull,
      root_cert=cert,
      require_channel_binding=true,
    )
    conn.close()
    false
  } catch {
    PgError::Auth("scram_plus_required") => true
    e => raise e
  }
  assert_true(refused)
}

///|
async test "PostgreSQL channel binding rejects an unverified TLS mode before dialing" {
  let refused = try {
    let conn = Conn::connect(
      user="unused",
      password="",
      database="unused",
      ssl_mode=Require,
      require_channel_binding=true,
    )
    conn.close()
    false
  } catch {
    PgError::Invalid("channel_binding_requires_verify_full") => true
    e => raise e
  }
  assert_true(refused)
}
