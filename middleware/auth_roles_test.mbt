///|
async test "role policy snapshots requirements and fails closed without membership" {
  let allowed = ["reader", "editor"]
  let checks : Array[(String, String)] = []
  let requires_role = authorize_any_role(roles=allowed, key="principal", has_role=(
    name,
    role,
  ) => {
    checks.push((name, role))
    name == "ada" && role == "reader"
  })
  allowed[0] = "guest"
  let empty = authorize_any_role(
    roles=[],
    has_role=(_, _) => true,
    key="principal",
  )
  let app = @web.App::new()
    .group("/reports", layers=[requires_role])
    .try_get("/today", _ => @web.Response::text("ok"))
    .done()
    .group("/restricted", layers=[empty])
    .try_get("/today", _ => @web.Response::text("ok"))
    .done()
  for
    (target, name, status) in [
      ("/reports/today", Some("ada"), 200),
      ("/reports/today", Some("leo"), 403),
      ("/reports/today", None, 403),
      ("/restricted/today", Some("ada"), 403),
    ] {
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    if name is Some(name) {
      req.extensions().set("principal", name)
    }
    assert_eq(app.handle(req).inner().status().code, status)
  }
  assert_eq(checks, [("ada", "reader"), ("leo", "reader"), ("leo", "editor")])
}
