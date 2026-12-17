///|
test "ordinary CRUD templates preserve typed values across placeholder styles" {
  let insert = Insert::new("drafts").set(["id", "note", "label", "payload"], [
    Integer(-17L),
    Null,
    Text(""),
    Blob(b"\x00\xffA"),
  ])
  let select = Select::new("drafts")
    .columns(["id", "payload"])
    .where_eq("id", Integer(-17L))
  let update = Update::new("drafts")
    .set("label", Text("ready"))
    .set("version", Integer(2L))
    .where_eq("id", Integer(-17L))
    .where_eq("version", Integer(1L))
  let remove = Delete::new("drafts").where_eq("id", Integer(-17L))
  for
    (style, a, b, c, d) in [
      (Placeholder::Question, "?", "?", "?", "?"),
      (Placeholder::Dollar, "$1", "$2", "$3", "$4"),
    ] {
    let created = insert.to_sql(style~)
    assert_eq(
      created.text,
      "INSERT INTO drafts (id, note, label, payload) VALUES (\{a}, \{b}, \{c}, \{d})",
    )
    assert_eq(created.params, [
      Integer(-17L),
      Null,
      Text(""),
      Blob(b"\x00\xffA"),
    ])
    let read = select.to_sql(style~)
    assert_eq(read.text, "SELECT id, payload FROM drafts WHERE id = \{a}")
    assert_eq(read.params, [Integer(-17L)])
    let changed = update.to_sql(style~)
    assert_eq(
      changed.text,
      "UPDATE drafts SET label = \{a}, version = \{b} WHERE id = \{c} AND version = \{d}",
    )
    assert_eq(changed.params, [
      Text("ready"),
      Integer(2L),
      Integer(-17L),
      Integer(1L),
    ])
    let deleted = remove.to_sql(style~)
    assert_eq(deleted.text, "DELETE FROM drafts WHERE id = \{a}")
    assert_eq(deleted.params, [Integer(-17L)])
  }
}
