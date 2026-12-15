///|
priv struct ReportReading {
  reading : Int64
}

///|
impl @db.RowDecoder for ReportReading with fn decode(row) {
  guard @db.row_int(row, "reading") is Some(reading) else { return None }
  Some({ reading, })
}

///|
async test "PostgreSQL typed queries reuse a row decoder for a bound report" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT reading FROM (VALUES ($1::text, 1), ($2::text, 2)) " +
    "AS samples(reading, slot) WHERE slot > $3 ORDER BY slot"
  let rows : Array[ReportReading] = conn.query_typed(sql, [
    Text("20"),
    Text("12"),
    Int(0L),
  ])
  assert_eq(rows.map(row => row.reading), [20L, 12L])
  let empty : Array[ReportReading] = conn.query_typed(sql, [
    Text("20"),
    Text("12"),
    Int(2L),
  ])
  assert_eq(empty.length(), 0)
  let rejected = try {
    let _ : Array[ReportReading] = conn.query_typed(sql, [
      Text("20"),
      Text("pending"),
      Int(0L),
    ])
    false
  } catch {
    PgError::Decode(message) => message.contains("row")
    e => raise e
  }
  assert_true(rejected)
  assert_eq(conn.query_params("SELECT $1::text", [Text("after")]), [
    [Some("after")],
  ])
}
