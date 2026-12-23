///|
#derive(@json.ToJson)
struct Note {
  id : Int32
  title : String
  revision : Int32
}

///|
#derive(@json.FromJson)
struct Edit {
  title : String
  revision : Int32
}

///|
fn decode(row : @db.Row) -> Note raise {
  guard @db.row_int(row, "id") is Some(id) &&
    @db.row_text(row, "title") is Some(title) &&
    @db.row_int(row, "revision") is Some(revision) else {
    raise Failure("unexpected note projection")
  }
  { id: id.to_int(), title, revision: revision.to_int(), }
}

///|
fn note_response(note : Note) -> @web.Response {
  let tag = "\"note-\{note.id}-r\{note.revision}\""
  @web.Response::json(note).header("ETag", tag)
}

///|
fn update(conn : @db.Conn, id : Int32, edit : Edit) -> Note? raise {
  let statement = conn.prepare(
    "UPDATE notes SET title = ?, revision = revision + 1 WHERE id = ? AND revision = ? RETURNING id, title, revision",
  )
  defer statement.finalize()
  let rows = statement.all([
    @db.Text(edit.title),
    @db.Integer(id.to_int64()),
    @db.Integer(edit.revision.to_int64()),
  ])
  match rows {
    [row] => Some(decode(row))
    [] => None
    _ => raise Failure("unexpected number of updated notes")
  }
}

///|
fn app(conn : @db.Conn) -> @web.App {
  @web.App::new()
  .try_get("/readyz", _ => @web.Response::text("ready"))
  .try_get("/notes/{id}", req => {
    let id : Int32 = req.param_typed("id")
    let query = conn.prepare(
      "SELECT id, title, revision FROM notes WHERE id = ?",
    )
    defer query.finalize()
    guard query.first([@db.Integer(id.to_int64())]) is Some(row) else {
      raise @web.HttpError::NotFound("note not found")
    }
    note_response(decode(row))
  })
  .try_put(
    "/notes/{id}",
    req => {
      let id : Int32 = req.param_typed("id")
      let edit : Edit = req.json()
      if edit.revision < 1 || edit.revision == 2147483647 {
        raise @web.HttpError::BadRequest(
          "revision is outside the editable range",
        )
      }
      let title = edit.title.trim().to_owned()
      if @validation.string_length(["title"], title, min=1, max=120)
        is Some(error) {
        return @web.Response::json(@validation.errors_to_json([error])).status(
          422,
        )
      }
      guard update(conn, id, { ..edit, title, }) is Some(note) else {
        return @web.Response::json({ "code": "revision_conflict" }).status(409)
      }
      note_response(note)
    },
    body_limit=1024L,
  )
}

///|
async fn main {
  try {
    let path = @env.get_env_var("REVISION_NOTE_DB").unwrap_or("")
    guard !path.is_empty() else {
      raise Failure("set REVISION_NOTE_DB explicitly")
    }
    let config = @server.Config::from_env(base=@server.Config::new())
    guard config.host == "127.0.0.1" else {
      raise Failure("revision note demo requires IPv4 loopback")
    }
    let conn = @db.Conn::open(path~, busy_ms=100)
    defer conn.close()
    conn.exec(
      "CREATE TABLE IF NOT EXISTS notes(id INTEGER PRIMARY KEY, title TEXT NOT NULL, revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 2147483647))",
    )
    conn.exec(
      "INSERT OR IGNORE INTO notes(id,title,revision) VALUES (1,'Draft',1)",
    )
    @server.run_with(app(conn), config~)
  } catch {
    error => {
      eprintln(error.to_string())
      @env.exit(1)
    }
  }
}
