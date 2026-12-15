///|
fn request(
  verb : @http.Method,
  target : String,
  body~ : Bytes = b"",
  auth~ : Bool = true,
) -> @web.Request {
  let headers = @http.Headers::new()
  headers.add("Content-Type", "application/json; charset=utf-8")
  if auth {
    headers.add("Authorization", "Bearer unit-test")
  }
  @web.Request::new(
    @http.Request::new(verb~, target~, version=@http.Http11, headers~, body~),
    [],
  )
}

///|
async test "the API requires auth but probes stay public" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  app.check()
  for path in ["/livez", "/readyz"] {
    let res = app.handle(request(@http.Get, path, auth=false))
    assert_eq(res.inner().status().code, 200)
  }
  let denied = app.handle(request(@http.Post, "/api/tasks", auth=false))
  assert_eq(denied.inner().status().code, 401)
  conn.exec("DROP TABLE tasks")
  let not_ready = app.handle(request(@http.Get, "/readyz", auth=false))
  assert_eq(not_ready.inner().status().code, 503)
  let live = app.handle(request(@http.Get, "/livez", auth=false))
  assert_eq(live.inner().status().code, 200)
}

///|
async test "a malformed or invalid task never reaches the database" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let malformed = app.handle(request(@http.Post, "/api/tasks", body=b"{"))
  assert_eq(malformed.inner().status().code, 400)
  let invalid = app.handle(
    request(
      @http.Post,
      "/api/tasks",
      body=b"{\"title\":\"   \",\"done\":false}",
    ),
  )
  assert_eq(invalid.inner().status().code, 422)
  let listed = app.handle(request(@http.Get, "/api/tasks"))
  assert_eq(@http.Body::bytes_of(listed.inner().body()), b"[]")
}

///|
async test "create a task and retrieve it after running migrations again" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let created = app.handle(
    request(
      @http.Post,
      "/api/tasks",
      body=b"{\"title\":\"ship\",\"done\":false}",
    ),
  )
  assert_eq(created.inner().status().code, 201)
  assert_eq(created.inner().headers().get("location"), Some("/api/tasks/1"))
  let restarted = routes(conn, "unit-test")
  let found = restarted.handle(request(@http.Get, "/api/tasks/1"))
  assert_eq(found.inner().status().code, 200)
  assert_eq(
    @http.Body::bytes_of(found.inner().body()),
    @http.Body::bytes_of(created.inner().body()),
  )
}
