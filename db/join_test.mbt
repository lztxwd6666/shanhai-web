///|
test "column joins keep bound filters and their order in the page and count" {
  let base = Select::new("public.members").where_eq(
    "members.tenant",
    Integer(7L),
  )
  let query = base
    .columns(["members.id", "tickets.id", "notes.body"])
    .inner_join("public.tickets", "members.id", "tickets.owner_id")
    .left_join("notes", "tickets.id", "notes.ticket_id")
    .where_eq("tickets.name", Text("O'Brien"))
    .order_by("members.id", Asc)
    .limit(10)
  let source = "public.members INNER JOIN public.tickets ON members.id = tickets.owner_id LEFT JOIN notes ON tickets.id = notes.ticket_id"
  let page = query.to_sql(style=Dollar)
  assert_eq(
    page.text,
    "SELECT members.id, tickets.id, notes.body FROM " +
    source +
    " WHERE members.tenant = $1 AND tickets.name = $2 ORDER BY members.id ASC LIMIT 10",
  )
  let count = query.to_count_sql(style=Dollar)
  assert_eq(
    count.text,
    "SELECT COUNT(*) AS n FROM " +
    source +
    " WHERE members.tenant = $1 AND tickets.name = $2",
  )
  assert_eq(page.params, [Integer(7L), Text("O'Brien")])
  assert_eq(count.params, page.params)
  assert_eq(
    query.to_count_sql().text,
    "SELECT COUNT(*) AS n FROM " +
    source +
    " WHERE members.tenant = ? AND tickets.name = ?",
  )
  assert_eq(
    base.to_sql().text,
    "SELECT * FROM public.members WHERE members.tenant = ?",
  )
}

///|
test "joins must connect an existing table to one new table using qualified column names" {
  let base = Select::new("members")
  for
    query in [
      Select::new("db.main.members").inner_join(
        "tickets", "members.id", "tickets.owner_id",
      ),
      base.inner_join("db.main.tickets", "members.id", "tickets.owner_id"),
      base.inner_join("tickets", "members.", "tickets.owner_id"),
      base.inner_join("tickets", "members.id", ".owner_id"),
      base.inner_join("tickets t", "members.id", "tickets.owner_id"),
      base.inner_join("tickets", "id", "tickets.owner_id"),
      base.left_join("tickets", "members.id", "owner_id"),
      base.left_join("tickets", "unknown.id", "tickets.owner_id"),
      base.left_join("tickets", "tickets.id", "tickets.owner_id"),
      base.left_join("tickets", "members.id", "members.id"),
      base.left_join("tickets", "members.id", "tickets.owner_id + 1"),
      base.left_join("tickets", "members.id", "s.tickets.owner_id"),
      base.left_join("other.MEMBERS", "members.id", "members.owner_id"),
      base
      .inner_join("tickets", "members.id", "tickets.owner_id")
      .left_join("Tickets", "members.id", "tickets.owner_id"),
    ] {
    for count in [true, false] {
      let invalid = try {
        ignore(if count { query.to_count_sql() } else { query.to_sql() })
        false
      } catch {
        DbError::Invalid(_) => true
        _ => false
      }
      assert_true(invalid)
    }
  }
}

///|
fn sqlite_join_rows(conn : Conn, sql : Sql) -> Array[Row] raise DbError {
  let stmt = conn.prepare(sql.text)
  defer stmt.finalize()
  stmt.all(sql.params)
}

///|
test "SQLite preserves duplicate names and counts joined, distinct and grouped results" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE members (id INTEGER, tenant INTEGER); " +
    "CREATE TABLE tickets (id INTEGER, owner_id INTEGER); " +
    "INSERT INTO members VALUES (1,7), (2,7), (3,8); " +
    "INSERT INTO tickets VALUES (11,1), (12,1), (13,3)",
  )
  let base = Select::new("main.members").where_eq("members.tenant", Integer(7L))
  let joined = base.left_join("main.tickets", "members.id", "tickets.owner_id")
  let page = joined
    .columns(["members.id", "tickets.id"])
    .order_by("members.id", Asc)
    .order_by("tickets.id", Asc)
    .limit(2)
    .offset(1)
  let rows = sqlite_join_rows(conn, page.to_sql())
  assert_eq(rows.length(), 2)
  assert_eq(rows[0].get_all("id"), [Integer(1L), Integer(12L)])
  assert_eq(rows[1].get_all("id"), [Integer(2L), Null])
  let inner = base
    .inner_join("tickets", "members.id", "tickets.owner_id")
    .where_gt("tickets.id", Integer(11L))
  let distinct = joined
    .columns(["members.id"])
    .where_not_null("tickets.id")
    .distinct()
  let grouped = joined
    .group_by(["members.id"], aggregates=[("n", Count("tickets.id"))])
    .order_by("members.id", Asc)
  let groups = sqlite_join_rows(conn, grouped.to_sql())
  assert_eq(groups.map(row => row_int(row, "n")), [Some(2L), Some(0L)])
  for
    (query, expected) in [
      (page, 3L),
      (inner, 1L),
      (distinct, 1L),
      (grouped, 2L),
    ] {
    let count = sqlite_join_rows(conn, query.to_count_sql())
    assert_eq(row_int(count[0], "n"), Some(expected))
  }
}
