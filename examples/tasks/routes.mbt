///|
fn task_id(req : @web.Request) -> @db.Value raise {
  let id : Int64 = req.param_typed("id")
  if id <= 0L {
    raise @web.HttpError::BadRequest("expected a positive id")
  }
  @db.Integer(id)
}

///|
fn trim_task_title(title : String) -> String {
  let mut offset = 0
  let mut start = 0
  let mut end = 0
  for ch in title {
    let next = offset + ch.utf16_len()
    if !ch.is_whitespace() {
      if end == 0 {
        start = offset
      }
      end = next
    }
    offset = next
  }
  title[start:end].to_owned()
}

///|
fn require_task_json(req : @web.Request) -> Unit raise {
  let ct = req.header("Content-Type").unwrap_or("")
  let media_type = ct.split(";").next().unwrap_or("").trim()
  if !@http.ascii_eq_ignore_case(media_type, "application/json") {
    raise @web.HttpError::Status(code=415, message="expected application/json")
  }
}

///|
/// Shape errors are 400. A well-formed task with an invalid value gets a
/// machine-readable 422 that identifies the field.
fn task_input(req : @web.Request) -> Result[TaskInput, @web.Response] raise {
  require_task_json(req)
  let input : TaskInput = req.json()
  let title = trim_task_title(input.title)
  if @validation.string_length(["title"], title, min=1, max=200) is Some(error) {
    return Err(
      @web.Response::json(@validation.errors_to_json([error])).status(422),
    )
  }
  Ok({ ..input, title, })
}

///|
fn page_arg(
  query : @http.Query,
  name : String,
  fallback : Int32,
) -> Int32 raise {
  match query.get_all(name) {
    [] => fallback
    [value] =>
      @string.parse_int(value) catch {
        _ => raise @web.HttpError::BadRequest("invalid " + name)
      }
    _ => raise @web.HttpError::BadRequest("duplicate " + name)
  }
}

///|
fn after_task_id(query : @http.Query) -> Int64? raise {
  match query.get_all("after_id") {
    [] => None
    [value] => {
      if !query.get_all("offset").is_empty() || value.is_empty() {
        raise @web.HttpError::BadRequest("expected after_id without offset")
      }
      for ch in value {
        if ch < '0' || ch > '9' {
          raise @web.HttpError::BadRequest("expected a positive after_id")
        }
      }
      let id = @string.parse_int64(value) catch {
        _ => raise @web.HttpError::BadRequest("invalid after_id")
      }
      if id <= 0L {
        raise @web.HttpError::BadRequest("expected a positive after_id")
      }
      Some(id)
    }
    _ => raise @web.HttpError::BadRequest("duplicate after_id")
  }
}

///|
/// Inject the connection so unit tests can use SQLite in memory.
fn routes(conn : @db.Conn, token : String) -> @web.App raise {
  let tasks = migrate(conn)
  let app = @web.App::new()
    .wrap(@mw.request_id())
    .wrap(@mw.logger(config=@mw.LoggerConfig::default().json()))
    .wrap(@mw.security_headers(config=@mw.SecurityHeaders::plaintext()))
    .try_get("/livez", _ => {
      @web.Response::text("ok").header("Cache-Control", "no-store")
    })
    .try_get("/readyz", _ => {
      check_tasks_table(conn) catch {
        _ =>
          return @web.Response::text("not ready")
            .status(503)
            .header("Cache-Control", "no-store")
      }
      @web.Response::text("ready").header("Cache-Control", "no-store")
    })
  let auth = @mw.bearer(config=@mw.BearerConfig::fixed(token~))
  let api = app.group("/api", layers=[auth])
  let api = api.try_get("/tasks", req => {
    let query = req.query()
    let limit = page_arg(query, "limit", 20)
    let offset = page_arg(query, "offset", 0)
    if limit < 1 || limit > 100 || offset < 0 {
      raise @web.HttpError::BadRequest("expected limit 1..100 and offset >= 0")
    }
    let filters : Array[@db.Predicate] = match query.get_all("done") {
      [] => []
      ["true"] => [@db.Eq("done", @db.Integer(1L))]
      ["false"] => [@db.Eq("done", @db.Integer(0L))]
      _ =>
        raise @web.HttpError::BadRequest(
          "expected a single done=true or done=false",
        )
    }
    if after_task_id(query) is Some(id) {
      filters.push(@db.Gt("id", @db.Integer(id)))
    }
    @web.Response::json(tasks.list_where(conn, filters, limit~, offset~))
  })
  let api = api.try_get("/tasks/{id}", req => {
    match tasks.find(conn, task_id(req)) {
      Some(task) => @web.Response::json(task)
      None => raise @web.HttpError::NotFound("task not found")
    }
  })
  let api = api.try_post(
    "/tasks",
    req => {
      let input = match task_input(req) {
        Ok(input) => input
        Err(response) => return response
      }
      let id = tasks.insert(conn, input.columns()).to_string()
      let created : Task = { id, title: input.title, done: input.done, }
      @web.Response::created_json(created, location="/api/tasks/" + id)
    },
    body_limit=4096L,
  )
  let api = api.try_put(
    "/tasks/{id}",
    req => {
      let id = task_id(req)
      let input = match task_input(req) {
        Ok(input) => input
        Err(response) => return response
      }
      if tasks.update(conn, id, input.columns()) == 0L {
        raise @web.HttpError::NotFound("task not found")
      }
      @web.Response::no_content()
    },
    body_limit=4096L,
  )
  let api = api.try_patch(
    "/tasks/{id}",
    req => {
      let id = task_id(req)
      require_task_json(req)
      let body : Json = req.json()
      let done = match body {
        Object(fields) if fields.length() == 1 =>
          match fields.get("done") {
            Some(True) => true
            Some(False) => false
            _ =>
              raise @web.HttpError::Status(
                code=400,
                message="expected one boolean done field",
              )
          }
        _ =>
          raise @web.HttpError::Status(
            code=400,
            message="expected one boolean done field",
          )
      }
      if tasks.update(conn, id, [
          ("done", @db.Integer(if done { 1L } else { 0L })),
        ]) ==
        0L {
        raise @web.HttpError::NotFound("task not found")
      }
      @web.Response::no_content()
    },
    body_limit=4096L,
  )
  let api = api.try_delete("/tasks/{id}", req => {
    if tasks.delete(conn, task_id(req)) == 0L {
      raise @web.HttpError::NotFound("task not found")
    }
    @web.Response::no_content()
  })
  api.done()
}
