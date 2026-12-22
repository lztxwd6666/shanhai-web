///|
/// IDs are decimal strings on the wire to preserve SQLite's entire Int64 range.
#derive(@json.ToJson)
struct Task {
  id : String
  title : String
  done : Bool
}

///|
#derive(@json.FromJson)
struct TaskInput {
  title : String
  done : Bool
}

///|
fn TaskInput::columns(self : TaskInput) -> Array[(String, @db.Value)] {
  [
    ("title", @db.Text(self.title)),
    ("done", @db.Integer(if self.done { 1L } else { 0L })),
  ]
}

///|
/// Confirm the Tasks read projection is accessible without changing the schema.
fn check_tasks_table(conn : @db.Conn) -> Unit raise @db.DbError {
  conn.exec("SELECT id, title, done FROM tasks LIMIT 1")
}

///|
/// Add a new version for a schema change; never edit an applied migration.
fn migrate(conn : @db.Conn) -> @db.Table[Task] raise {
  let _ = @db.run(conn, [
    @db.Migration::new(
      version=1L,
      name="create_tasks",
      sql="CREATE TABLE tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, done INTEGER NOT NULL CHECK (done IN (0, 1)))",
    ),
  ]) catch {
    error => raise Failure(error.to_string())
  }
  @db.Table::new(
    name="tasks",
    id_column="id",
    columns=["id", "title", "done"],
    decode=row => {
      guard @db.row_int(row, "id") is Some(id) else { return None }
      guard @db.row_text(row, "title") is Some(title) else { return None }
      guard row.get("done") is Some(raw) else { return None }
      guard raw.as_bool() is Some(done) else { return None }
      Some({ id: id.to_string(), title, done, })
    },
  )
}
