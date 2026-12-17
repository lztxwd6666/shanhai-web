///|
const REPORT_IDENTITY : String = "report-identity"

///|
/// The role-gated HTML report from docs/AUTHENTICATION.md.
fn private_report_app(
  verify~ : async (String) -> @mw.BearerVerification,
  has_role~ : (String, String) -> Bool,
  display_name~ : (String) -> String,
) -> @web.App raise @template.LayoutError {
  let no_store = @web.Layer::new("private-report-no-store", (req, next) => {
    next.call_or_error(req).header("Cache-Control", "no-store")
  })
  let auth = @mw.bearer_async(verify~, key=REPORT_IDENTITY)
  let policy = @mw.authorize_any_role(
    roles=["report-reader"],
    has_role~,
    key=REPORT_IDENTITY,
  )
  let layout = @template.TemplateLayout::new([
    @template.LayoutPart::Fragment(
      @template.Template::new([@template.Piece::Text("<main>")]),
    ),
    @template.LayoutPart::Slot("report", @template.Template::new([])),
    @template.LayoutPart::Fragment(
      @template.Template::new([@template.Piece::Text("</main>")]),
    ),
  ])
  @web.App::new()
  .try_get("/health", _ => @web.Response::text("ok"))
  .group("/reports", layers=[no_store, auth, policy])
  .try_get("/today", req => {
    guard @mw.identity(req, key=REPORT_IDENTITY) is Some(id) else {
      return @web.Response::text("forbidden").status(403)
    }
    let report = @template.Template::new([
      @template.Piece::Text("<h1>Report for "),
      @template.Piece::Value(display_name(id)),
      @template.Piece::Text("</h1>"),
    ])
    let page = layout.compose(slots=Map([("report", report)]))
    @web.Response::html(page.render())
  })
  .done()
}

///|
fn report_fixture(
  rendered : Array[String],
) -> @web.App raise @template.LayoutError {
  private_report_app(
    verify=fn(token) {
      match token {
        "fixture-reader" => @mw.BearerVerification::Accepted("staff-7")
        "fixture-guest" => @mw.BearerVerification::Accepted("guest-8")
        "fixture-unavailable" => @mw.BearerVerification::Unavailable
        _ => @mw.BearerVerification::Rejected
      }
    },
    has_role=(id, role) => id == "staff-7" && role == "report-reader",
    display_name=id => {
      rendered.push(id)
      "Café & tea"
    },
  )
}

///|
async fn request_report(
  app : @web.App,
  token : String?,
) -> @testkit.TestResponse {
  let req = @testkit.TestRequest::new(@http.Get, "/reports/today")
  match token {
    Some(value) => req.with_header("Authorization", "Bearer " + value).send(app)
    None => req.send(app)
  }
}

///|
async test "private report distinguishes authentication, policy denial, and provider outage" {
  let rendered : Array[String] = []
  let app = report_fixture(rendered)
  for
    (token, status, challenge, body) in [
      (Some("fixture-guest"), 403, None, b"forbidden"),
      (None, 401, Some("Bearer"), b"unauthorized"),
      (Some("fixture-expired"), 401, Some("Bearer"), b"unauthorized"),
      (Some("fixture-unavailable"), 503, None, b"service unavailable"),
    ] {
    let res = request_report(app, token)
    assert_eq(res.status(), status)
    assert_eq(res.body(), body)
    assert_eq(res.header("WWW-Authenticate"), challenge)
    assert_eq(res.header("Cache-Control"), Some("no-store"))
  }
  assert_true(rendered.is_empty())
}

///|
async test "only the approved report renders escaped data and cannot be cached" {
  let rendered : Array[String] = []
  let app = report_fixture(rendered)
  let public = @testkit.TestRequest::new(@http.Get, "/health").send(app)
  assert_eq(public.status(), 200)
  assert_eq(public.header("Cache-Control"), None)
  assert_true(rendered.is_empty())

  let report = request_report(app, Some("fixture-reader"))
  assert_eq(report.status(), 200)
  assert_eq(report.header("Content-Type"), Some("text/html; charset=utf-8"))
  assert_eq(report.header("Cache-Control"), Some("no-store"))
  assert_eq(
    report.body(),
    b"<main><h1>Report for Caf\xc3\xa9 &amp; tea</h1></main>",
  )
  assert_eq(rendered, ["staff-7"])
}
