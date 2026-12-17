///|
async test "prepared typed reports retain ordered rows and recover after decoder failure" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT reading FROM (VALUES ($1::text, 1), ($2::text, 2)) " +
    "AS samples(reading, slot) WHERE slot > $3 ORDER BY slot"
  let report = conn.prepare_query(sql)
  let rows : Array[ReportReading] = report.query_typed([
    Text("23"),
    Text("18"),
    Int(0L),
  ])
  assert_eq(rows.map(row => row.reading), [23L, 18L])
  let empty : Array[ReportReading] = report.query_typed([
    Text("23"),
    Text("18"),
    Int(2L),
  ])
  assert_eq(empty.length(), 0)
  let rejected = try {
    let _ : Array[ReportReading] = report.query_typed([
      Text("23"),
      Text("pending"),
      Int(0L),
    ])
    false
  } catch {
    PgError::Decode("row 2 did not decode") => true
    e => raise e
  }
  assert_true(rejected)
  let next : Array[ReportReading] = report.query_typed([
    Text("23"),
    Text("19"),
    Int(1L),
  ])
  assert_eq(next.map(row => row.reading), [19L])
  let lookup = "SELECT count(*) FROM pg_prepared_statements WHERE statement = $1"
  assert_eq(conn.query_params(lookup, [Text(sql)]), [[Some("1")]])
  report.close()
}
