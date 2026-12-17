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

///|
async test "PostgreSQL binary floats preserve signed zero and nonfinite values" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT $1::real AS single, $2::double precision AS wide"
  let prepared = conn.prepare_query(sql)
  let rows = conn.query_rows_binary(sql, [
    Text("1.00000011920928955078125"),
    Text("1.0000000000000002"),
  ])
  assert_binary_float_pair(rows, 0x3ff0000020000000UL, 0x3ff0000000000001UL)
  let zeros = prepared.query_rows_binary([Text("-0"), Text("-0")])
  assert_binary_float_pair(zeros, 0x8000000000000000UL, 0x8000000000000000UL)
  let inf = prepared.query_rows_binary([Text("Infinity"), Text("-Infinity")])
  assert_binary_float_pair(inf, 0x7ff0000000000000UL, 0xfff0000000000000UL)
  let nan = prepared.query_rows_binary([Text("NaN"), Text("NaN")])
  guard nan[0].values() is [@db.Real(single), @db.Real(wide)] else {
    fail("expected real results")
  }
  assert_true(single.is_nan() && wide.is_nan())
  let nulls = prepared.query_rows_binary([Null, Null])
  assert_eq(nulls[0].values(), [@db.Null, @db.Null])
  prepared.close()
}

///|
fn assert_binary_float_pair(
  rows : Array[@db.Row],
  a : UInt64,
  b : UInt64,
) -> Unit raise {
  guard rows[0].values() is [@db.Real(single), @db.Real(wide)] else {
    fail("expected real results")
  }
  assert_eq(single.reinterpret_as_uint64(), a)
  assert_eq(wide.reinterpret_as_uint64(), b)
}
