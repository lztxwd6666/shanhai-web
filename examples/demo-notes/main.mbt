///|
/// A small notes service, written the way a user would write one.
///
/// Its job is to be a realistic dogfood of the public API, not a showcase: a
/// session-backed login, an HTML page rendered with `template`, a JSON API
/// under a route group, and a guard that gates the group. If any of that needs
/// a workaround, the workaround is the finding.

///|
/// One note. `ToJson` is derived, so the API response is the record.
#derive(@json.ToJson)
pub(all) struct Note {
  id : Int32
  title : String
  body : String
}

///|
/// The in-memory store. A real service would use `db`; the point here is the
/// HTTP surface, and the store is not what is under test.
struct Store {
  mut next_id : Int32
  mut notes : Array[Note]
}

///|
fn Store::new() -> Store {
  { next_id: 1, notes: [], }
}

///|
fn Store::create(self : Store, title : String, body : String) -> Note {
  let note = { id: self.next_id, title, body, }
  self.next_id = self.next_id + 1
  self.notes.push(note)
  note
}

///|
fn Store::find(self : Store, id : Int32) -> Note? {
  for note in self.notes {
    if note.id == id {
      return Some(note)
    }
  }
  None
}

///|
fn Store::delete(self : Store, id : Int32) -> Bool {
  let kept = []
  let mut found = false
  for note in self.notes {
    if note.id == id {
      found = true
    } else {
      kept.push(note)
    }
  }
  self.notes = kept
  found
}

///|
/// The session cookie's signing key. A real deployment reads this from the
/// environment; a fixed key keeps the example runnable with no setup.
fn session_config() -> @mw.SessionConfig {
  @mw.SessionConfig::new(
    secret=@utf8.encode("demo-notes-session-key-32-bytes-min"),
  )
}

///|
/// The header the demo API expects instead of a login form. A real app would
/// verify the session cookie; this keeps the API testable with curl.

///|
/// Who a request is, if anyone. Read from the session the login route set.
fn current_user(req : @web.Request) -> String? {
  req.extensions().get(@mw.SESSION_KEY)
}

///|
/// Require the demo API key header and answer `401` when it is missing.
///
/// This is a layer, not a guard, on purpose: a guard that rejects makes the
/// route invisible (a 404), which is the right default for hiding whether a
/// resource exists, but the wrong answer for an API client that forgot a key.
/// A layer can name the status.
fn api_key_layer() -> @web.Layer {
  @web.Layer::new("api-key", (req, next) => {
    match req.header("X-Api-Key") {
      Some(v) if v == "demo-key" => next.call_or_error(req)
      _ =>
        @web.Response::json({ "error": @json.Json::string("missing api key") })
        .status(401)
        .header("WWW-Authenticate", "ApiKey")
    }
  })
}

///|
/// Wrap a JSON value as a `200` response.
fn json(value : @json.Json) -> @web.Response {
  @web.Response::json(value)
}

///|
async fn main {
  let store = Store::new()
  let app = @web.App::new()
  // Every response gets the security headers; the API group additionally gets
  // a guard, which is the reason groups exist.
  let app = app.wrap(@mw.security_headers())
  let app = app.wrap(@mw.session(config=session_config()))

  // Public pages.
  let app = app.try_route(@http.Method::Get, "/", req => {
    let who = current_user(req).unwrap_or("guest")
    let notes = store.notes
    let rows = @buffer.Buffer()
    for note in notes {
      rows.write_string_utf8(
        "<li><a href=\"/notes/" +
        note.id.to_string() +
        "\">" +
        @template.escape_html(note.title) +
        "</a></li>",
      )
    }
    let page = @template.Template::new([
      @template.Piece::Text(
        "<!doctype html><meta charset=utf-8><title>notes</title><h1>notes</h1><p>signed in as ",
      ),
      @template.Piece::Value(who),
      @template.Piece::Text("</p><ul>"),
      @template.Piece::Trusted(@utf8.decode_lossy(rows.to_bytes())),
      @template.Piece::Text("</ul>"),
    ])
    @web.Response::html(page.render())
  })

  let app = app.try_route(@http.Method::Get, "/login", req => {
    // A real login verifies a password; the demo takes a name and issues the
    // session, so the session middleware can be exercised end to end.
    let user = req.query_or("user", "ada")
    req.extensions().set(@mw.SESSION_NEW_KEY, user)
    @web.Response::redirect("/")
  })

  // The API group: a guard plus JSON error responses, on /api only.
  let api = app.group("/api", layers=[api_key_layer()])
  let api = api.try_route(@http.Method::Get, "/notes", _req => {
    // `Array[Note]` is not `Json`; build the array explicitly.
    let out = []
    for note in store.notes {
      out.push(note)
    }
    json({ "notes": out })
  })
  let api = api.try_route(@http.Method::Post, "/notes", req => {
    let title = req.query_or("title", "untitled")
    let body = req.query_or("body", "")
    let note = store.create(title, body)
    @web.Response::json({
      "id": @json.Json::number(note.id.to_double()),
      "title": @json.Json::string(note.title),
    })
    .status(201)
    .header("Location", "/api/notes/" + note.id.to_string())
  })
  let api = api.try_route(@http.Method::Get, "/notes/{id}", req => {
    let id : Int32 = req.param_typed("id")
    match store.find(id) {
      Some(note) => @web.Response::json(note)
      None =>
        @web.Response::json({ "error": @json.Json::string("not found") }).status(
          404,
        )
    }
  })
  let api = api.try_route(@http.Method::Delete, "/notes/{id}", req => {
    let id : Int32 = req.param_typed("id")
    if store.delete(id) {
      @web.Response::no_content()
    } else {
      @web.Response::json({ "error": @json.Json::string("not found") }).status(
        404,
      )
    }
  })
  let app = api.done()

  // A JSON 404 for the API, an HTML 404 elsewhere.
  let app = app.fallback(
    @web.Service::new("fallback", req => {
      if req.path().has_prefix("/api/") {
        @web.Response::json({ "error": @json.Json::string("not found") }).status(
          404,
        )
      } else {
        @web.Response::html("<h1>404</h1>").status(404)
      }
    }),
  )

  // Deferred registration errors (a bad pattern) are a startup failure, not a
  // silent 404: `try_route` records them and `check` reports them.
  app.check() catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }

  // Port 8099 by default; set SHANHAI_DEMO_PORT to run a second instance.
  let port = match @env.get_env_var("SHANHAI_DEMO_PORT") {
    Some(text) =>
      @string.parse_int(text) catch {
        _ => 8099
      }
    None => 8099
  }
  let config = @server.Config::new(host="127.0.0.1", port~)
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}
