///|
const REPORT_IDENTITY : String = "report-identity"

///|
fn report_page(req : @web.Request, title : String) -> @web.Response {
  guard @mw.identity(req, key=REPORT_IDENTITY) is Some(id) else {
    return @web.Response::text("forbidden").status(403)
  }
  let display_name = if id == "staff-a" { "Reader A" } else { "Reader B & Co" }
  let page = @template.Template::new([
    @template.Piece::Text("<main><h1>"),
    @template.Piece::Value(title),
    @template.Piece::Text(" for "),
    @template.Piece::Value(display_name),
    @template.Piece::Text("</h1></main>"),
  ])
  @web.Response::html(page.render())
}

///|
fn private_reports(store : @mw.TokenBucketStore) -> @web.App {
  let no_store = @web.Layer::new("private-report-no-store", (req, next) => {
    next.call_or_error(req).header("Cache-Control", "no-store")
  })
  let auth = @mw.bearer_async(
    verify=fn(token) {
      match token {
        "fixture-reader-a" => @mw.BearerVerification::Accepted("staff-a")
        "fixture-reader-b" => @mw.BearerVerification::Accepted("staff-b")
        _ => @mw.BearerVerification::Rejected
      }
    },
    key=REPORT_IDENTITY,
  )
  let policy = @mw.authorize_any_role(
    roles=["report-reader"],
    has_role=(id, role) => {
      (id == "staff-a" || id == "staff-b") && role == "report-reader"
    },
    key=REPORT_IDENTITY,
  )
  let quota = @mw.rate_limit_identity(
    store~,
    now=() => 100UL,
    key=REPORT_IDENTITY,
    cost=req => {
      if req.matched_route_pattern() == Some("/reports/archive") {
        2UL
      } else {
        1UL
      }
    },
  )
  @web.App::new()
  .group("/reports", layers=[no_store, auth, policy, quota])
  .try_get("/today", req => report_page(req, "Today"))
  .try_get("/archive", req => report_page(req, "Archive"))
  .done()
}

///|
let verifier : String =
  #|import http.client
  #|import sys
  #|
  #|def report(view, reader, expected):
  #|    connection = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|    try:
  #|        connection.request("GET", "/reports/" + view,
  #|            headers={"Authorization": "Bearer fixture-reader-" + reader})
  #|        response = connection.getresponse()
  #|        assert response.status == 200
  #|        assert response.getheader("Cache-Control") == "no-store"
  #|        assert response.getheader("Content-Type") == "text/html; charset=utf-8"
  #|        assert response.read(256) == expected
  #|    finally:
  #|        connection.close()
  #|
  #|report("today", "a", b"<main><h1>Today for Reader A</h1></main>")
  #|report("archive", "a", b"<main><h1>Archive for Reader A</h1></main>")
  #|report("today", "b", b"<main><h1>Today for Reader B &amp; Co</h1></main>")

///|
async fn main {
  if @env.get_env_var("SHANHAI_REPORT_JWT_PROOF") is Some("1") {
    serve_jwt_report()
    return
  }
  guard @mw.TokenBucketStore::new(max_entries=2, capacity=3UL, interval=10UL)
    is Some(store) else {
    abort("invalid fixture store")
  }
  let app = private_reports(store)
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", verifier, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
    })
  })
  // A spent one token for today and two for the archive; B spent one.
  // Reclaim after stopping the listener task, using the fixture's clock.
  assert_eq(store.reclaim_full(now=110UL), 1)
  assert_eq(store.reclaim_full(now=120UL), 0)
  assert_eq(store.reclaim_full(now=130UL), 1)
  println(
    "verified three private report responses and weighted shared identity quota",
  )
}
