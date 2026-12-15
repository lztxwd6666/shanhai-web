///|
fn reading_bits(row : @db.Row) -> UInt64? {
  match row.get("reading") {
    Some(@db.Real(reading)) => Some(reading.reinterpret_as_uint64())
    _ => None
  }
}

///|
async test "PostgreSQL typed insert preserves signed zero through RETURNING and later reads" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let negative_zero_bits = 0x8000000000000000UL
  let control = conn.query_rows("SELECT $1::float8 AS reading", [Text("-0")])
  assert_eq(reading_bits(control[0]), Some(negative_zero_bits))
  ignore(
    conn.execute(
      "CREATE TEMP TABLE measurements (id bigint GENERATED ALWAYS AS " +
      "IDENTITY PRIMARY KEY, reading float8 NOT NULL)",
    ),
  )
  let measurements = PgTable::new(
    name="measurements",
    id_column="id",
    columns=["reading"],
    decode=reading_bits,
  )
  let readings = [
    negative_zero_bits.reinterpret_as_double(),
    0.0,
    -1.25,
    0x7ff0000000000000UL.reinterpret_as_double(),
    0xfff0000000000000UL.reinterpret_as_double(),
  ]
  for reading in readings {
    assert_eq(
      measurements.insert_get(conn, [("reading", @db.Real(reading))]),
      reading.reinterpret_as_uint64(),
    )
  }
  assert_eq(
    measurements.list(conn),
    readings.map(x => x.reinterpret_as_uint64()),
  )
}
