///|
test "SQLite report counts distinct known customers beside all sales" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sales (account INTEGER, customer TEXT)")
  let seed = conn.prepare("INSERT INTO sales VALUES (?, ?)")
  defer seed.finalize()
  let customers : Array[Value] = [Text("Ada"), Text("Ada"), Text("Ben"), Null]
  for customer in customers {
    seed.execute([Integer(7L), customer])
  }
  let sql = Select::new("sales")
    .where_eq("account", Integer(7L))
    .aggregate([("sales_n", CountAll)])
    .count_distinct("customer", label="buyers")
    .to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  assert_eq(stmt.all(sql.params)[0].values(), [Integer(4L), Integer(2L)])
}

///|
test "standalone distinct count returns zero and validates its report shape" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE sales (customer TEXT)")
  let count = Select::new("sales").count_distinct(
    "sales.customer",
    label="buyers",
  )
  let sql = count.to_sql()
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  assert_eq(stmt.all(sql.params)[0].get("buyers"), Some(Integer(0L)))
  for
    invalid in [
      count.count_distinct("customer", label="BUYERS"),
      Select::new("sales").count_distinct(
        "customer.name.extra.",
        label="buyers",
      ),
      count.having("unknown", Equal, Integer(1L)),
      count.having("buyers", Equal, Real(1.5)),
    ] {
    let rejected = try {
      ignore(invalid.to_sql())
      false
    } catch {
      DbError::Invalid(_) => true
      e => raise e
    }
    assert_true(rejected)
  }
}
