///|
test "model preview emits exact scalar and nullable decoder branches in declaration order" {
  guard @schema_codegen.RowTypeName::parse("BookRow") is Some(name) else {
    fail("name")
  }
  let columns : Array[@schema_codegen.ColumnSpec] = [
    { name: "from", kind: Text, nullable: false, },
    { name: "edition", kind: Integer, nullable: true, },
    { name: "rating", kind: Real, nullable: false, },
    { name: "cover", kind: Blob, nullable: true, },
  ]
  let generated = @schema_codegen.render_row_model_source(name, columns[:])
  assert_eq(
    generated,
    (
      #|pub(all) struct BookRow {
      #|  field_from : String
      #|  field_edition : Int64?
      #|  field_rating : Double
      #|  field_cover : Bytes?
      #|}
      #|
      #|pub impl @db.RowDecoder for BookRow with fn decode(row) {
      #|  guard row.get_all("from") is [@db.Text(field_from)] else { return None }
      #|  let field_edition = match row.get_all("edition") {
      #|    [@db.Integer(value)] => Some(value)
      #|    [@db.Null] => None
      #|    _ => return None
      #|  }
      #|  guard row.get_all("rating") is [@db.Real(field_rating)] else { return None }
      #|  let field_cover = match row.get_all("cover") {
      #|    [@db.Blob(value)] => Some(value)
      #|    [@db.Null] => None
      #|    _ => return None
      #|  }
      #|  Some({
      #|    field_from,
      #|    field_edition,
      #|    field_rating,
      #|    field_cover,
      #|  })
      #|}
      #|
    ),
  )
}
