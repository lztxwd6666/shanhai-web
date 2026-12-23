///|
/// Required fixture configuration, supplied only by the owned loopback runner.
fn required_jwt_fixture_env(name : String) -> String {
  guard @env.get_env_var(name) is Some(value) && !value.is_empty() else {
    abort("missing private report fixture configuration: " + name)
  }
  value
}

///|
async fn serve_jwt_report() -> Unit {
  let secret = required_jwt_fixture_env("SHANHAI_REPORT_JWT_SECRET")
  let cert = required_jwt_fixture_env("SHANHAI_REPORT_JWT_CERT")
  let key = required_jwt_fixture_env("SHANHAI_REPORT_JWT_KEY")
  let port = @string.parse_int(
    required_jwt_fixture_env("SHANHAI_REPORT_JWT_PORT"),
  )
  guard @mw.jwt_hs256(
      secret~,
      issuer="shanhai-report-fixture",
      audience="catalog-reports",
      now=() => 100L,
      key=REPORT_IDENTITY,
    )
    is Some(auth) else {
    abort("invalid private report JWT fixture configuration")
  }
  let no_store = @web.Layer::new("private-report-no-store", (req, next) => {
    next.call_or_error(req).header("Cache-Control", "no-store")
  })
  let policy = @mw.authorize_any_role(
    roles=["report-reader"],
    has_role=(id, role) => id == "staff-b" && role == "report-reader",
    key=REPORT_IDENTITY,
  )
  let app = @web.App::new()
    .group("/reports", layers=[no_store, auth, policy])
    .try_get("/today", req => report_page(req, "Today"))
    .done()
  @server.run_tls(
    app,
    cert,
    key,
    config=@server.Config::new(host="127.0.0.1", port~),
  )
}
