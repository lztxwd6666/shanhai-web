///|
fn catalog_labels_fixture() -> @db.Conn raise {
  if @env.get_env_var("SHANHAI_SQLITE_CATALOG_LABELS_FIXTURE") is Some(path) {
    return @db.Conn::open_read_only(path~)
  }
  let conn = @db.Conn::memory()
  conn.exec(
    "CREATE TABLE products (id INTEGER PRIMARY KEY, category TEXT NOT NULL, amount REAL) STRICT;" +
    "CREATE VIEW catalog AS SELECT id AS product_id, amount FROM products",
  )
  conn
}

///|
test "result column naming does not change catalog model source" {
  let conn = catalog_labels_fixture()
  defer conn.close()
  let name = @codegen.RowTypeName::parse("Product").unwrap()
  let view = @codegen.RowTypeName::parse("CatalogView").unwrap()
  conn.exec("PRAGMA short_column_names=ON; PRAGMA full_column_names=OFF")
  let table_source = @sqlite_codegen.render_table_source(
    conn,
    name,
    table="products",
  )
  let view_source = @sqlite_codegen.render_view_source(
    conn,
    view,
    view="catalog",
  )
  assert_true(table_source.contains("field_category : String\n"))
  assert_true(view_source.contains("field_product_id : Int64?\n"))
  for (short, full) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
    conn.exec(
      "PRAGMA short_column_names=\{short}; PRAGMA full_column_names=\{full}",
    )
    assert_eq(
      @sqlite_codegen.render_table_source(conn, name, table="products"),
      table_source,
    )
    assert_eq(
      @sqlite_codegen.render_view_source(conn, view, view="catalog"),
      view_source,
    )
    let probe = conn.prepare("SELECT id, [category] FROM products")
    defer probe.finalize()
    let labels = if full == 1 {
      ["products.id", "products.category"]
    } else if short == 1 {
      ["id", "category"]
    } else {
      ["id", "[category]"]
    }
    assert_eq([probe.column_name(0), probe.column_name(1)], labels)
  }
}
