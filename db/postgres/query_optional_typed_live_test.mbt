///|
async test "optional typed PostgreSQL queries distinguish missing, rejected and ambiguous rows" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let sql = "SELECT reading FROM (VALUES ($1::text, 1), ($2::text, 2)) " +
    "AS samples(reading, slot) WHERE slot > $3 ORDER BY slot"
  let none : ReportReading? = conn.query_optional_typed(sql, [
    Text("20"),
    Text("13"),
    Int(2L),
  ])
  assert_eq(none.map(row => row.reading), None)
  let one : ReportReading? = conn.query_optional_typed(sql, [
    Text("20"),
    Text("13"),
    Int(1L),
  ])
  assert_eq(one.map(row => row.reading), Some(13L))
  let rejected = try {
    let _ : ReportReading? = conn.query_optional_typed(sql, [
      Text("20"),
      Text("pending"),
      Int(1L),
    ])
    false
  } catch {
    PgError::Decode("result_row=1") => true
    e => raise e
  }
  assert_true(rejected)
  let ambiguous = try {
    let _ : ReportReading? = conn.query_optional_typed(sql, [
      Text("pending"),
      Text("13"),
      Int(0L),
    ])
    false
  } catch {
    PgError::Decode("expected_at_most_one_result_row") => true
    e => raise e
  }
  assert_true(ambiguous)
  let reused : ReportReading? = conn.query_optional_typed(sql, [
    Text("20"),
    Text("14"),
    Int(1L),
  ])
  assert_eq(reused.map(row => row.reading), Some(14L))
}
