///|
/// README: quick start routes.
pub fn quick_start_routes() -> @web.App {
  @web.App::new()
  .try_get("/", _ => @web.Response::text("hello, 山海"))
  .try_get("/users/{id}", req => {
    @web.Response::json({
      "id": req.param("id").unwrap_or(""),
      "greeting": "welcome",
    })
  })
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
/// README: middleware stack, outermost-first.
pub fn middleware_stack(
  app : @web.App,
  registry : @observe.Registry,
) -> @web.App {
  app
  .wrap(@mw.security_headers())
  .wrap(@mw.logger())
  .wrap(@mw.cors(config=@mw.CorsConfig::permissive()))
  .wrap(@mw.compress())
  .wrap(@observe.metrics(registry))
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
/// README: virtual hosts, one listener serving several names.
pub fn virtual_hosts(app : @web.App) -> @web.App {
  let shop : &@web.Guard = @web.HostGuard::{ host: "shop.example", }
  let group = app.group("", guards=[shop])
  let group = group.try_get("/catalog", _ => @web.Response::text("catalog"))
  group.done()
}

///|
/// docs/PROTOCOL.md / README: routing and patterns.
pub fn routing() -> Unit {
  let p = @router.Pattern::compile("/users/{id}/posts/{rest:*}") catch {
    _ => return
  }
  ignore(p.match_path("/users/42/posts/a/b"))
  let ranked = @router.rank_by_static_prefix([p], prefix_of=pattern => {
    pattern.static_prefix_len()
  })
  ignore(ranked.length())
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
/// README: write-side predicates for UPDATE and DELETE.
pub fn write_predicate() -> Unit raise {
  let update = @db.Update::new("users")
    .set("deleted_at", @db.Text("now"))
    .where_pred(@db.Predicate::IsNull("deleted_at"))
    .to_sql()
  let delete = @db.Delete::new("sessions")
    .where_pred(@db.Predicate::Lt("expires_at", @db.Text("2026-01-01")))
    .to_sql()
  ignore(update)
  ignore(delete)
}

///|
/// README: returning the inserted row, and an all-default insert.
pub fn insert_returning() -> Unit raise {
  let insert = @db.Insert::new("users")
    .set(["name"], [@db.Text("ada")])
    .returning_columns(["id", "created_at"])
    .to_sql()
  let audit = @db.Insert::new("audit")
    .default_values()
    .returning_columns(["id"])
    .to_sql()
  ignore(insert)
  ignore(audit)
}

///|
/// README: a guarded write that reports how many rows changed.
pub fn guarded_write() -> Unit raise {
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, version INTEGER)",
  )
  let users = @db.Table::new(
    name="users",
    id_column="id",
    columns=["id", "name", "version"],
    decode=fn(_row : @db.Row) -> @db.Value? { None },
  )
  let changed = users.update_where(
    conn,
    [("name", @db.Text("ada")), ("version", @db.Integer(2L))],
    [
      @db.Predicate::Eq("id", @db.Integer(1L)),
      @db.Predicate::Eq("version", @db.Integer(1L)),
    ],
  )
  ignore(changed)
}

///|
/// README: a guarded PostgreSQL write that reports how many rows changed.
pub async fn pg_guarded_write(conn : @pg.Conn) -> Unit {
  let users = @pg.PgTable::new(
    name="users",
    id_column="id",
    columns=["id", "name", "version"],
    decode=fn(_row : @db.Row) -> @db.Value? { None },
  )
  let changed = users.update_where(
    conn,
    [("name", @db.Text("ada")), ("version", @db.Integer(2L))],
    [
      @db.Predicate::Eq("id", @db.Text("1")),
      @db.Predicate::Eq("version", @db.Integer(1L)),
    ],
  )
  ignore(changed)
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

///|
/// README: typed path parameter (a bad value is a 400).
pub fn typed_param(req : @web.Request) -> @web.Response raise {
  let id : Int64 = req.param_typed("id")
  @web.Response::json({ "id": id.to_string() })
}

///|
/// README: a custom middleware layer.
pub fn request_id_layer() -> @web.Layer {
  @web.Layer::new("request-id", (req, next) => {
    req.extensions().set("request-id", @util.random_token(16).unwrap_or(""))
    next.call_or_error(req)
  })
}

///|
/// README: serving a WebSocket with permessage-deflate.
pub fn websocket_serve(req : @web.Request) -> @web.Response {
  let key = @ws.validate(req) catch {
    _ => return @web.Response::text("not a websocket upgrade").status(400)
  }
  let deflate = @ws.negotiate(req)
  @ws.accept(req, key, deflate?, async fn(conn) {
    while conn.recv() is Some(message) {
      conn.send_text(@utf8.decode_lossy(message.payload))
    }
  })
}

///|
/// README: signed session middleware.
pub fn sessions(app : @web.App) -> @web.App {
  let secret = @util.crypto_random(32).unwrap_or(@utf8.encode("dev-only"))
  let config = @mw.SessionConfig::new(secret~)
  app.wrap(@mw.session(config~))
}

///|
/// README: a server-side session store with a positive lifetime.
pub fn store_sessions(app : @web.App, cache : @cache.Lru) -> @web.App {
  let store_config = @mw.SessionStoreConfig::default()
    .ttl(3600L)
    .unwrap_or(@mw.SessionStoreConfig::default())
  app.wrap(@mw.session_store(cache, config=store_config))
}

///|
/// README: revoking the session a request was loaded under.
pub async fn session_logout(cache : @cache.Lru, req : @web.Request) -> Unit {
  match req.extensions().get(@mw.SESSION_ID_KEY) {
    Some(sid) => @mw.revoke_session(cache, sid)
    None => ()
  }
}

///|
/// README: password hashing.
pub fn passwords(password : String) -> Bool raise {
  let stored = @util.hash_password(password)
  @util.verify_password(password, stored)
}

///|
/// README: Redis.
pub async fn redis_use() -> String? {
  let conn = @redis.Conn::connect(host="127.0.0.1", port=6379) catch {
    _ => return None
  }
  @redis.set(conn, "greeting", "hello", ex=60L) catch {
    _ => return None
  }
  @redis.get(conn, "greeting") catch {
    _ => None
  }
}

///|
/// README: object storage behind the Storage trait.
pub async fn storage_use(png : Bytes) -> Unit {
  let store = @storage.Local::new(root="/var/lib/app/uploads")
  @storage.Storage::put(store, "avatars/7.png", png) catch {
    _ => ()
  }
}

///|
/// README: OTLP metrics export.
pub async fn otlp_export(registry : @observe.Registry) -> Unit {
  @observe.export_metrics(
    registry,
    config=@observe.ExporterConfig::new(
      endpoint="http://127.0.0.1:4318/v1/metrics",
    ),
  ) catch {
    _ => ()
  }
}

///|
/// README: tracing middleware outside the logger.
pub fn tracing_middleware(
  app : @web.App,
  buffer : @observe.SpanBuffer,
) -> @web.App {
  // Tracing must be outside the logger: `Trace::of_request` reads only the
  // extensions the tracing layer writes, so a logger wrapped outside tracing
  // sees None instead of a wrong parent span.
  app.wrap(@observe.tracing(buffer)).wrap(@mw.logger())
}

///|
/// README: a manual child span under the request's server span.
pub fn manual_child_span(
  req : @web.Request,
  buffer : @observe.SpanBuffer,
) -> Unit {
  match @observe.Trace::of_request(req) {
    Some(parent) => {
      let child = @observe.Span::start(
        "db.query",
        parent~,
        kind=@observe.SpanKind::Client,
      )
      match child {
        Some(child) => {
          let child = child
            .attribute(
              "db.system",
              @observe.AttributeValue::StringValue("postgres"),
            )
            .finish()
          buffer.push(child)
        }
        None => ()
      }
    }
    None => ()
  }
}

///|
/// README: propagate the current trace to an outbound request.
pub fn outbound_traceparent(req : @web.Request) -> String? {
  match @observe.Trace::of_request(req) {
    Some(trace) => Some(trace.to_header())
    None => None
  }
}

///|
/// README: OTLP traces export.
pub async fn otlp_traces_export(buffer : @observe.SpanBuffer) -> Unit {
  @observe.export_spans(
    buffer.drain(),
    config=@observe.ExporterConfig::new(
      endpoint="http://127.0.0.1:4318/v1/traces",
    ),
  ) catch {
    _ => ()
  }
}

///|
/// README: HTTP client.
pub async fn client_use() -> Unit {
  let client = @client.Client::new()
  defer client.close()
  let response = client.send(
    @client.Request::new(verb="GET", url="https://example.com/"),
  ) catch {
    _ => return
  }
  println(response.status)
  println(response.text())
}

///|
/// README: drive a real HTTP/1.1 connection over a scripted transport.
pub async fn scripted_transport() -> Unit {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hi")) catch {
    _ => return
  }
  let scripted = @server.ScriptedTransport::new(
    b"GET / HTTP/1.1\r\nHost: a\r\n\r\n",
  )
  let transport : &@server.Transport = scripted
  let conn = @server.Connection::new(transport)
  @server.serve_connection(app, conn, @server.Config::new()) catch {
    _ => ()
  }
  let written = scripted.written()
  println(written.length())
  println(scripted.is_closed())
}

///|
/// README: language negotiation and a message catalog.
pub fn i18n_usage() -> @web.App raise {
  let catalog = @i18n.Catalog::new(default="en", locales=[
    ("en", [("hello", "Hello")]),
    ("zh", [("hello", "你好")]),
  ])
  let app = @web.App::new()
  let app = app.get("/hello", req => {
    let locale = catalog.locale_of(req)
    @web.Response::text(catalog.message(locale, "hello").unwrap_or("Hello"))
  })
  app.wrap(@i18n.layer(catalog))
}

///|
/// docs/EXTRACTORS.md: aggregate every rejection into one 422 envelope.
pub fn validated_signup(body : Map[String, @json.Json]) -> @web.Response {
  let rules : Array[(Map[String, @json.Json]) -> @validation.Violation?] = [
    fn(body) {
      if body.get("age") is None {
        Some(@validation.Violation::{
          path: ["age"],
          code: "missing",
          args: Map([]),
        })
      } else {
        None
      }
    },
    fn(body) {
      match body.get("name") {
        Some(@json.Json::String(name)) if name.length() > 10 =>
          Some(@validation.Violation::{
            path: ["name"],
            code: "length",
            args: Map([("max", @json.Json::number(10.0))]),
          })
        _ => None
      }
    },
  ]
  let errors = rules.filter_map(fn(rule) { rule(body) })
  @web.Response::json(@validation.errors_to_json(errors)).status(422)
}

///|
/// docs/EXTRACTORS.md: one optional translator closure, locale captured by
/// the application; returning `None` leaves the envelope neutral.
pub fn localized_signup(
  body : Map[String, @json.Json],
  locale : String,
) -> @web.Response {
  let errors = match body.get("name") {
    Some(@json.Json::String(name)) if name.length() > 10 =>
      [
        @validation.Violation::{
          path: ["name"],
          code: "length",
          args: Map([("max", @json.Json::number(10.0))]),
        },
      ]
    _ => []
  }
  let translate = fn(error : @validation.Violation) -> String? {
    match locale {
      "zh" =>
        if error.code == "length" {
          Some("长度超出上限")
        } else {
          None
        }
      "ja" =>
        if error.code == "length" {
          Some("長さが上限を超えています")
        } else {
          None
        }
      _ => None
    }
  }
  @web.Response::json(@validation.errors_to_json(errors, message=translate)).status(
    422,
  )
}

///|
/// README: read an embedded resource by name and report the pack identity.
///
/// `items()` enumerates the build manifest, `get` is an O(log n) lookup that
/// tolerates one leading slash, and `digest` is the whole-pack identity a
/// cache key or a release version can use.
pub fn resource_pack_shared_lookup(
  pack : @resource.Pack,
) -> (Bytes?, String, Int32) {
  let bytes = match pack.get("/index.html") {
    Some(entry) => Some(entry.content)
    None => None
  }
  (bytes, pack.digest(), pack.items().length())
}

///|
/// README: mount an embedded pack under `/assets`.
pub fn embedded_assets(app : @web.App, pack : @resource.Pack) -> @web.App {
  app.try_route(
    @http.Method::Get,
    "/assets/{path:*}",
    @resource.pack_handler(pack, prefix="/assets"),
  )
}

///|
pub async fn testkit_widget_example() -> Unit {
  let app = @web.App::new().post("/widgets", req => {
    let count : Int32 = req.json()
    @web.Response::json(count + 1).status(201)
  })
  let response = @testkit.TestRequest::new(@http.Post, "/widgets")
    .with_json(@json.parse("4"))
    .send(app)
  assert_eq(response.status(), 201)
  assert_eq(response.header("content-type"), Some("application/json"))
  assert_eq(response.json(), @json.parse("5"))
}
