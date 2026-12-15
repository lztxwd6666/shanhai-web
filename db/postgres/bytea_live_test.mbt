///|
async test "PostgreSQL typed rows round trip every byte under either bytea_output form" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  let source = @buffer.Buffer()
  for i in 0..<256 {
    source.write_byte(i.to_byte())
  }
  let all_bytes = source.to_bytes()
  let boundary = b"\x00\x5cA\xff"
  let text = "\\000\\\\A\\377"
  let sql = "SELECT $1::bytea AS payload, $2::bytea AS boundary, $3::bytea AS empty, $4::bytea AS plain, NULL::bytea AS missing, $5::text AS label"
  let bindings : Array[Param] = [
    Bytes(all_bytes),
    Bytes(boundary),
    Bytes(b""),
    Bytes(b"abc ' ~"),
    Text(text),
  ]
  for mode in ["escape", "hex"] {
    ignore(
      conn.execute_params("SELECT set_config('bytea_output', $1, false)", [
        Text(mode),
      ]),
    )
    let typed = conn.query_rows(sql, bindings)
    assert_eq(typed.length(), 1)
    assert_eq(
      typed[0].values(),
      [
        @db.Blob(all_bytes),
        @db.Blob(boundary),
        @db.Blob(b""),
        @db.Blob(b"abc ' ~"),
        @db.Null,
        @db.Text(text),
      ],
      msg=mode,
    )
    let raw = conn.query_params("SELECT $1::bytea", [Bytes(boundary)])
    assert_eq(raw, [[Some(if mode == "escape" { text } else { "\\x005c41ff" })]])
  }
}
