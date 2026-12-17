///|
test "named row source can emit multiple distinct types with unchanged fields" {
  let columns : Array[@schema_codegen.ColumnSpec] = [
    { name: "edition", kind: Integer, nullable: true, },
  ]
  let title = @schema_codegen.RowTypeName::parse("CatalogRow2").unwrap()
  let other = @schema_codegen.RowTypeName::parse("CoverRow").unwrap()
  let source = @schema_codegen.render_named_row_source(title, columns[:]) +
    @schema_codegen.render_named_row_source(other, columns[:])
  assert_eq(
    source, "pub(all) struct CatalogRow2 {\n  field_edition : Int64?\n}\npub(all) struct CoverRow {\n  field_edition : Int64?\n}\n",
  )
}

///|
test "generated row type names reject unsupported spellings" {
  for text in ["", "catalogRow", "2Catalog", "Catalog Row", "Édition"] {
    assert_true(@schema_codegen.RowTypeName::parse(text) is None)
  }
  assert_true(@schema_codegen.RowTypeName::parse("A") is Some(_))
}
