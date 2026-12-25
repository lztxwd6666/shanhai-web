///|
#derive(Eq, Debug)
priv struct Utf8Record {
  body : String
  payload : Bytes
}

///|
impl RowDecoder for Utf8Record with fn decode(row) {
  guard row.get("body") is Some(Text(body)) &&
    row.get("payload") is Some(Blob(payload)) else {
    return None
  }
  Some({ body, payload, })
}

///|
test "SQLite typed result reads reject malformed TEXT without changing raw reads" {
  let conn = Conn::memory()
  defer conn.close()
  let stmt = conn.prepare("SELECT CAST(? AS TEXT) AS body, ? AS payload")
  defer stmt.finalize()
  let bad : Array[Value] = [Blob(b"a\xffb"), Blob(b"a\xffb")]
  stmt.bind(bad)
  assert_eq(stmt.step(), StepResult::Row)
  assert_eq(stmt.column_value(0), Text("a�b"))
  assert_eq(stmt.current_row().at(1), Some(Blob(b"a\xffb")))
  stmt.reset()
  let raw = stmt.first(bad).unwrap()
  assert_eq(raw.at(0), Some(Text("a�b")))
  assert_eq(raw.at(1), Some(Blob(b"a\xffb")))
  assert_eq(stmt.all(bad)[0].at(0), Some(Text("a�b")))

  for operation in ["first", "all", "optional"] {
    let message = try {
      match operation {
        "first" => {
          let row : Utf8Record? = stmt.one_typed(bad)
          ignore(row)
        }
        "all" => {
          let rows : Array[Utf8Record] = stmt.all_typed(bad)
          ignore(rows)
        }
        _ => {
          let row : Utf8Record? = stmt.optional_typed(bad)
          ignore(row)
        }
      }
      ""
    } catch {
      DbError::Decode(message) => message
      error => raise error
    }
    assert_eq(message, "invalid UTF-8 in SQLite text column 1")
  }
  let valid : Utf8Record? = stmt.optional_typed([
    Text("正常\u{0}"),
    Blob(b"a\xffb"),
  ])
  assert_eq(valid, Some({ body: "正常\u{0}", payload: b"a\xffb", }))
}
