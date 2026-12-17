///|
test "row source preserves scalar types nullability and declaration order" {
  let columns : Array[@schema_codegen.ColumnSpec] = [
    { name: "from", kind: Text, nullable: false, },
    { name: "edition", kind: Integer, nullable: true, },
    { name: "rating", kind: Real, nullable: true, },
    { name: "cover", kind: Blob, nullable: false, },
  ]
  assert_eq(
    @schema_codegen.render_row_source(columns[:]),
    "pub(all) struct GeneratedRow {\n  field_from : String\n  field_edition : Int64?\n  field_rating : Double?\n  field_cover : Bytes\n}\n",
  )
}

///|
test "row source rejects empty, unsupported and duplicate declarations" {
  let duplicate : Array[@schema_codegen.ColumnSpec] = [
    { name: "edition", kind: Integer, nullable: true, },
    { name: "edition", kind: Text, nullable: false, },
  ]
  let unsupported : Array[@schema_codegen.ColumnSpec] = [
    { name: "Display Name", kind: Text, nullable: false, },
  ]
  let rejected = try @schema_codegen.render_row_source(duplicate[:]) catch {
    @schema_codegen.RowSourceError::DuplicateColumn(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("edition"))
  let rejected = try @schema_codegen.render_row_source(unsupported[:]) catch {
    @schema_codegen.RowSourceError::InvalidColumn(name) => Some(name)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some("Display Name"))
  let empty = try @schema_codegen.render_row_source([]) catch {
    @schema_codegen.RowSourceError::EmptyColumns => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(empty)
}
