///|
priv struct MappedTask {
  id : String
  label : String?
}

///|
priv suberror MapFailure {
  MissingLabel(String)
}

///|
fn map_task(row : Array[String?]) -> MappedTask raise {
  guard row is [Some(id), label] else { fail("unexpected task columns") }
  { id, label, }
}

///|
fn seed_tasks(conn : Conn) -> Unit raise MysqlError {
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE tasks (id int, project varchar(20), label varchar(20))",
      [],
    ),
  )
  ignore(
    conn.execute("INSERT INTO tasks VALUES (1,?,?),(2,?,NULL),(3,?,?)", [
      "inbox", "", "inbox", "inbox", "茶",
    ]),
  )
}

///|
test "MariaDB maps ordered positional results and distinguishes NULL from empty" {
  guard local_conn() is Some(conn) else { return }
  defer conn.close()
  seed_tasks(conn)
  let sql = "SELECT id, label FROM tasks WHERE project = ? ORDER BY id"
  let tasks = conn.query_map(sql, ["inbox"], decode=map_task)
  assert_eq(tasks.map(task => (task.id, task.label)), [
    ("1", Some("")),
    ("2", None),
    ("3", Some("茶")),
  ])
  let mut calls = 0
  let empty = conn.query_map(sql, ["later"], decode=row => {
    calls = calls + 1
    row
  })
  assert_eq(empty.length(), 0)
  assert_eq(calls, 0)
  let rejected = try {
    ignore(
      conn.query_map(sql, ["inbox"], decode=fn(row) raise {
        calls = calls + 1
        let task = map_task(row)
        guard task.label is Some(label) else {
          raise MapFailure::MissingLabel(task.id)
        }
        label
      }),
    )
    false
  } catch {
    MapFailure::MissingLabel("2") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(calls, 2)
  assert_eq(conn.query("SELECT ?", ["reused"]), [[Some("reused")]])
}
