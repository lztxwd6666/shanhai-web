///|
#derive(@json.FromJson)
struct Registration {
  request_id : String
  title : String
}

///|
#derive(@json.ToJson)
struct Receipt {
  id : String
  request_id : String
  title : String
}

///|
fn receipt(row : @db.Row) -> Receipt raise {
  guard @db.row_int(row, "id") is Some(id) &&
    @db.row_text(row, "request_id") is Some(request_id) &&
    @db.row_text(row, "title") is Some(title) else {
    raise Failure("unexpected registration projection")
  }
  { id: id.to_string(), request_id, title, }
}

///|
fn register(conn : @db.Conn, input : Registration) -> (Int32, Receipt) raise {
  let insert = conn.prepare(
    "INSERT INTO registrations(request_id,title) VALUES (?,?) ON CONFLICT(request_id) DO NOTHING RETURNING id,request_id,title",
  )
  defer insert.finalize()
  // Drain RETURNING before looking up an existing receipt or returning to HTTP.
  match insert.all([@db.Text(input.request_id), @db.Text(input.title)]) {
    [row] => return (201, receipt(row))
    [] => ()
    _ => raise Failure("unexpected number of registration rows inserted")
  }
  let lookup = conn.prepare(
    "SELECT id,request_id,title FROM registrations WHERE request_id = ?",
  )
  defer lookup.finalize()
  guard lookup.first([@db.Text(input.request_id)]) is Some(row) else {
    raise Failure("registration receipt disappeared")
  }
  let saved = receipt(row)
  if saved.title != input.title {
    raise @web.HttpError::Status(
      code=409,
      message="request ID already used for a different title",
    )
  }
  (200, saved)
}

///|
fn app(conn : @db.Conn) -> @web.App {
  @web.App::new()
  .try_get("/readyz", _ => @web.Response::text("ready"))
  .try_post(
    "/registrations",
    req => {
      let input : Registration = req.json()
      let key = input.request_id
      guard key.length() > 0 &&
        key.length() <= 64 &&
        key
        .iter()
        .all(c => {
          (c >= 'a' && c <= 'z') ||
          (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') ||
          c == '-' ||
          c == '_'
        }) else {
        raise @web.HttpError::BadRequest(
          "expected 1–64 ASCII letters, digits, hyphens or underscores in request_id",
        )
      }
      if @validation.string_length(["title"], input.title, min=1, max=120)
        is Some(error) {
        return @web.Response::json(@validation.errors_to_json([error])).status(
          422,
        )
      }
      let (status, saved) = register(conn, input)
      @web.Response::json(saved).status(status)
    },
    body_limit=1024L,
  )
}

///|
async fn main {
  try {
    let path = @env.get_env_var("REGISTRATION_DB").unwrap_or("")
    guard !path.is_empty() else {
      raise Failure("set REGISTRATION_DB explicitly")
    }
    let config = @server.Config::from_env(base=@server.Config::new())
    guard config.host == "127.0.0.1" else {
      raise Failure("registration demo requires IPv4 loopback")
    }
    let conn = @db.Conn::open(path~, busy_ms=100)
    defer conn.close()
    conn.exec(
      "CREATE TABLE IF NOT EXISTS registrations(id INTEGER PRIMARY KEY, request_id TEXT NOT NULL UNIQUE, title TEXT NOT NULL)",
    )
    @server.run_with(app(conn), config~)
  } catch {
    error => {
      eprintln(error.to_string())
      @env.exit(1)
    }
  }
}
