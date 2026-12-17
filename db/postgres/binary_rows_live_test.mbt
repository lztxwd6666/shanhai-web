///|
async test "PostgreSQL binary rows preserve integer widths, booleans, bytes and null" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let data = b"\x00\xff\x41"
  let rows = conn.query_rows_binary(
    "SELECT $1::int2 AS small, $2::int4 AS medium, $3::int8 AS large, " +
    "$4::bool AS yes, $5::bool AS no, $6::bytea AS payload, $7::int8 AS absent",
    [
      Int(-32768L),
      Int(-2147483648L),
      Int(-9223372036854775807L - 1L),
      Bool(true),
      Bool(false),
      Bytes(data),
      Null,
    ],
  )
  assert_eq(rows[0].names(), [
    "small", "medium", "large", "yes", "no", "payload", "absent",
  ])
  assert_eq(rows[0].values(), [
    @db.Integer(-32768L),
    @db.Integer(-2147483648L),
    @db.Integer(-9223372036854775807L - 1L),
    @db.Integer(1L),
    @db.Integer(0L),
    @db.Blob(data),
    @db.Null,
  ])
}

///|
async test "unsupported binary types fail after draining and the connection can be reused" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let rejected = try {
    ignore(conn.query_rows_binary("SELECT $1::text", [Text("unsupported")]))
    false
  } catch {
    PgError::Decode("unsupported_binary_type_oid=25") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(conn.query_params("SELECT $1::text", [Text("ready")]), [
    [Some("ready")],
  ])
}
