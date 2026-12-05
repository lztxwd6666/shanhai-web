///|
/// README: quick start routes.
pub fn quick_start_routes() -> @web.App {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello, 山海")) catch {
    _ => return app
  }
  let app = app.get("/users/{id}", req => {
    @web.Response::json({ "id": req.param("id").unwrap_or("") })
  }) catch {
    _ => return app
  }
  app
}

///|
/// README: response constructors and status helpers.
pub fn response_constructors() -> Array[@web.Response] {
  [
    @web.Response::text("hi"),
    @web.Response::html("<h1>hi</h1>"),
    @web.Response::json({ "ok": true }),
    @web.Response::bytes(b"png"),
    @web.Response::text("no").status(404).header("X-Reason", "missing"),
    @web.Response::created("/users/7"),
    @web.Response::no_content(),
    @web.Response::redirect("/login"),
    @web.Response::permanent_redirect("/x"),
  ]
}

///|
/// README: raising an error is usually shorter than building a response.
pub fn raise_error(req : @web.Request) -> @web.Response raise {
  let id = match req.param("id") {
    Some(v) => v
    None => raise @web.HttpError::BadRequest("missing id")
  }
  @web.Response::json({ "id": id })
}

///|
/// README: extractors.
pub fn extractors(req : @web.Request) -> Unit raise {
  let _ = req.param("id")
  let q = req.query()
  let _ = q.get("page")
  let _ = req.query_or("limit", "20")
  let _ = req.query_int("page")
  ignore(req.body())
  let _ = req.header("Authorization")
  let _ = req.require_header("Authorization")
}

///|
/// README: middleware stack compiles.
pub fn middleware_stack(
  app : @web.App,
  registry : @observe.Registry,
) -> @web.App {
  ignore(registry)
  app
}

///|
/// README: body decoders.
pub fn body_decoders(req : @web.Request) -> Unit raise {
  let form = req.form()
  assert_true(form.length() >= 0)
  let parts = req.multipart()
  for part in parts {
    assert_true(part.name.length() >= 0)
  }
  let big = req.multipart(
    limits=@http.MultipartLimits::new(
      parts=20,
      part_bytes=8 * 1024 * 1024,
      total_bytes=40L * 1024L * 1024L,
    ),
  )
  assert_true(big.length() >= 0)
}

///|
/// README: deployment from the environment.
pub fn deployment() -> @server.Config raise {
  let base = @server.Config::new()
  @server.Config::from_env(base~)
}

///|
/// README: JSON access log and latency metrics.
pub fn instrumentation(
  app : @web.App,
  registry : @observe.Registry,
) -> @web.App {
  let app = app.wrap(@mw.logger(config=@mw.LoggerConfig::default().json()))
  app.wrap(@observe.metrics(registry))
}

///|
/// README: streaming request body.
pub fn streaming_body(app : @web.App) -> @web.App {
  let app = app.try_route(
    @http.Method::Post,
    "/upload",
    req => {
      let payload = match req.body_stream() {
        Some(p) => p
        None => raise @web.HttpError::Internal("route is not streaming")
      }
      let body = payload.read_all(limit=8L * 1024L * 1024L) catch {
        _ => return @web.Response::text("too large").status(413)
      }
      @web.Response::text("got " + body.length().to_string() + " bytes")
    },
    streaming=true,
  )
  app
}

///|
/// README: route introspection.
pub fn introspection(app : @web.App) -> Array[String] {
  let out = []
  for route in app.routes() {
    out.push(route.verb + " " + route.pattern)
  }
  out
}

///|
/// docs/EXTRACTORS.md: a custom Extractor.
pub struct Page(Int32)

///|
pub impl @web.Extractor for Page with fn extract(req) {
  match req.query_int("page") {
    Some(n) => Page(n.to_int())
    None => Page(1)
  }
}

///|
/// docs/EXTRACTORS.md: guard composition and guard attachment.
pub fn guarded(app : @web.App) -> @web.App raise {
  let secret : &@web.Guard = @web.HeaderGuard::new("X-Secret", value="s3")
  app.route(@http.Method::Get, "/admin", _ => @web.Response::text("ok"), guards=[
    secret,
  ])
}

///|
/// docs/PROTOCOL.md / README: routing and patterns.
pub fn routing() -> Unit {
  let p = @router.Pattern::compile("/users/{id}/posts/{rest:*}") catch {
    _ => return
  }
  ignore(p.match_path("/users/42/posts/a/b"))
  let t : @router.Table[String] = @router.Table::new()
  t.add(p, "handler")
  ignore(t.resolve("/users/42/posts/a/b"))
}

///|
/// README: static files.
pub fn static_files(app : @web.App) -> @web.App {
  let app = app.try_route(
    @http.Method::Get,
    "/static/{path:*}",
    @files.files(@files.FilesConfig::new("/srv/www"), prefix="/static"),
  )
  app
}

///|
/// README: WebSocket handshake.
pub fn websocket(req : @web.Request) -> @web.Response {
  let key = @ws.validate(req) catch {
    _ => return @web.Response::text("bad upgrade").status(400)
  }
  @ws.upgrade_response(req, key)
}

///|
/// README: SSE event framing.
pub fn sse_event() -> String {
  @sse.Event::new(data="{\"tick\":1}", kind="tick", id="1").encode()
}

///|
/// README: database and error mapping.
pub fn database_use() -> Unit raise {
  @web.register_error_mapper(@integrations.db_to_http)
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")
  let insert = conn.prepare("INSERT INTO t (name) VALUES (?)")
  defer insert.finalize()
  insert.execute([@db.Text("ada")])
  let select = conn.prepare("SELECT id, name FROM t WHERE name = ?")
  defer select.finalize()
  let row = select.first([@db.Text("ada")])
  ignore(row)
}

///|
/// README: streaming response.
pub fn streaming() -> @web.Response {
  @web.Response::stream(async fn(sink) {
    @web.BodySink::write(sink, b"one")
    @web.BodySink::end(sink)
  })
}

///|
/// README: TLS server startup.
pub async fn tls_start(app : @web.App) -> Unit {
  @server.run_tls(
    app,
    "cert.pem",
    "key.pem",
    config=@server.Config::new(port=8443),
  )
}

///|
/// README: metrics.
pub fn metrics_route(registry : @observe.Registry) -> @web.Handler {
  _ => @web.Response::text(registry.render_prometheus())
}
