///|
async test "a role-qualified report also requires a ready workspace policy" {
  let mut rendered = 0
  let app = @web.App::new()
    .group("/reports", layers=[
      @mw.bearer_async(verify=token => {
        match token {
          "fixture-ready" => @mw.BearerVerification::Accepted("report-reader")
          "fixture-paused" => @mw.BearerVerification::Accepted("backup-reader")
          _ => @mw.BearerVerification::Rejected
        }
      }),
      @mw.authorize_identity_async(
        decide=@mw.all_identity_policies([
          id => {
            if id == "report-reader" || id == "backup-reader" {
              @mw.IdentityAuthorization::Allow
            } else {
              @mw.IdentityAuthorization::Deny
            }
          },
          id => {
            if id == "report-reader" {
              @mw.IdentityAuthorization::Allow
            } else {
              @mw.IdentityAuthorization::Unavailable
            }
          },
        ]),
      ),
    ])
    .try_get("/inventory", _ => {
      rendered += 1
      @web.Response::text("inventory report")
    })
    .done()
  let fixture = @testkit.TestRequest::new(@http.Get, "/reports/inventory")
  let paused = fixture
    .with_header("Authorization", "Bearer fixture-paused")
    .send(app)
  assert_eq(paused.status(), 503)
  assert_eq(rendered, 0)
  let ready = fixture
    .with_header("Authorization", "Bearer fixture-ready")
    .send(app)
  assert_eq(ready.status(), 200)
  assert_eq(ready.body(), b"inventory report")
  assert_eq(rendered, 1)
}
