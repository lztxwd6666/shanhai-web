///|
priv struct ReportReading {
  reading : Int64
}

///|
impl RowDecoder for ReportReading with fn decode(row) {
  guard row_int(row, "reading") is Some(reading) else { return None }
  Some({ reading, })
}

///|
test "SQLite typed reports identify the rejected row in result order" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE samples (sample INTEGER, reading INTEGER)")
  let seed = conn.prepare("INSERT INTO samples VALUES (?, ?)")
  defer seed.finalize()
  seed.execute([Integer(3L), Integer(33L)])
  seed.execute([Integer(1L), Integer(11L)])
  seed.execute([Integer(2L), Null])
  let stmt = conn.prepare(
    "SELECT reading FROM samples WHERE sample <= ? ORDER BY sample",
  )
  defer stmt.finalize()
  let message = try {
    let _ : Array[ReportReading] = stmt.all_typed([Integer(3L)])
    "unexpected success"
  } catch {
    DbError::Decode(text) => text
    e => raise e
  }
  assert_eq(message, "result_row=2")
  let ordered : Array[ReportReading] = stmt.all_typed([Integer(1L)])
  assert_eq(ordered.map(row => row.reading), [11L])
  let empty : Array[ReportReading] = stmt.all_typed([Integer(0L)])
  assert_eq(empty.length(), 0)
}
