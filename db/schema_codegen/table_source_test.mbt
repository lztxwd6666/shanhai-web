///|
test "table model preview includes ordered projection and checked key" {
  guard @schema_codegen.RowTypeName::parse("BookRow") is Some(name) else {
    fail("fixture name")
  }
  let cols : Array[@schema_codegen.ColumnSpec] = [
    { name: "id", kind: Integer, nullable: false, },
    { name: "title", kind: Text, nullable: true, },
  ]
  let source = @schema_codegen.render_table_model_source(
    name,
    table="books",
    key="id",
    cols[:],
  )
  assert_true(
    source.has_prefix(@schema_codegen.render_row_model_source(name, cols[:])),
  )
  assert_true(
    source.contains(
      "pub fn BookRow::table_schema() -> @db.TableSchema[BookRow]",
    ),
  )
  assert_true(
    source.contains(
      "name=\"books\", id_column=\"id\", columns=[\"id\", \"title\"]",
    ),
  )
  let rejected = try {
    ignore(
      @schema_codegen.render_table_model_source(
        name,
        table="books",
        key="title",
        cols[:],
      ),
    )
    false
  } catch {
    @schema_codegen.TableModelError::InvalidKey("title") => true
    e => raise e
  }
  assert_true(rejected)
}

///|
test "table model preview can preserve a single schema qualifier" {
  let name = @schema_codegen.RowTypeName::parse("BookRow").unwrap()
  let cols : Array[@schema_codegen.ColumnSpec] = [
    { name: "id", kind: Integer, nullable: false, },
  ]
  let source = @schema_codegen.render_table_model_source(
    name,
    table="main.books",
    key="id",
    cols[:],
  )
  assert_true(source.contains("name=\"main.books\""))
  for table in ["main..books", "main.temp.books", "Main.books"] {
    let rejected = try {
      ignore(
        @schema_codegen.render_table_model_source(
          name,
          table~,
          key="id",
          cols[:],
        ),
      )
      false
    } catch {
      @schema_codegen.TableModelError::InvalidTable(_) => true
      error => raise error
    }
    assert_true(rejected)
  }
}
