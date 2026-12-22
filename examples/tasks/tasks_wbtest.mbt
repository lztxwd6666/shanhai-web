///|
fn request(
  verb : @http.Method,
  target : String,
  body~ : Bytes = b"",
  auth~ : Bool = true,
) -> @testkit.TestRequest {
  let req = @testkit.TestRequest::new(verb, target)
    .with_header("Content-Type", "application/json; charset=utf-8")
    .with_body(body)
  if auth {
    req.with_header("Authorization", "Bearer unit-test")
  } else {
    req
  }
}

///|
async test "the API requires auth but probes stay public" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  app.check()
  for path in ["/livez", "/readyz"] {
    let res = request(@http.Get, path, auth=false).send(app)
    assert_eq(res.status(), 200)
    assert_true(res.header_values("X-Request-Id").length() == 1)
  }
  let denied = request(@http.Post, "/api/tasks", auth=false).send(app)
  assert_eq(denied.status(), 401)
  conn.exec("DROP TABLE tasks")
  let not_ready = request(@http.Get, "/readyz", auth=false).send(app)
  assert_eq(not_ready.status(), 503)
  let live = request(@http.Get, "/livez", auth=false).send(app)
  assert_eq(live.status(), 200)
}

///|
async test "a malformed or invalid task never reaches the database" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let malformed = request(@http.Post, "/api/tasks", body=b"{").send(app)
  assert_eq(malformed.status(), 400)
  let invalid = request(
    @http.Post,
    "/api/tasks",
    body=b"{\"title\":\"   \",\"done\":false}",
  ).send(app)
  assert_eq(invalid.status(), 422)
  let listed = request(@http.Get, "/api/tasks").send(app)
  assert_eq(listed.body(), b"[]")
}

///|
async test "create a task and retrieve it after running migrations again" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let created = request(
    @http.Post,
    "/api/tasks",
    body=b"{\"title\":\"ship\",\"done\":false}",
  ).send(app)
  assert_eq(created.status(), 201)
  assert_eq(created.header_values("Location"), ["/api/tasks/1"])
  assert_eq(created.header_values("Content-Type"), ["application/json"])
  assert_eq(created.body(), b"{\"id\":\"1\",\"title\":\"ship\",\"done\":false}")
  let restarted = routes(conn, "unit-test")
  let found = request(@http.Get, "/api/tasks/1").send(restarted)
  assert_eq(found.status(), 200)
  assert_eq(found.body(), created.body())
}

///|
async test "title validation counts Unicode scalar values rather than UTF-16 units" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  for size in [199, 200] {
    let json = @json.parse(
      "{\"title\":\"" + "a".repeat(size) + "🌊\",\"done\":false}",
    )
    let res = request(@http.Post, "/api/tasks").with_json(json).send(app)
    assert_eq(res.status(), if size == 199 { 201 } else { 422 })
  }
}

///|
async test "task title trims Unicode whitespace without changing its text" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let invalid = request(@http.Post, "/api/tasks")
    .with_json({ "title": "　　", "done": false })
    .send(app)
  assert_eq(invalid.status(), 422)
  assert_eq(invalid.json(), {
    "schema_version": 1,
    "errors": [
      { "path": "/title", "code": "length", "args": { "min": 1, "max": 200 } },
    ],
  })
  let created = request(@http.Post, "/api/tasks")
    .with_json({ "title": "　京都　🌊　", "done": false })
    .send(app)
  assert_eq(created.status(), 201)
  let saved = request(@http.Get, "/api/tasks/1").send(app)
  assert_eq(saved.json(), { "id": "1", "title": "京都　🌊", "done": false })
}

///|
async test "updating completion for a missing task returns not found" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let result = request(@http.Patch, "/api/tasks/1")
    .with_json({ "done": true })
    .send(app)
  assert_eq(result.status(), 404)
}

///|
async test "completion list accepts an ID cursor and requires one pagination mode" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  let page = request(@http.Get, "/api/tasks?after_id=9223372036854775807").send(
    app,
  )
  assert_eq(page.status(), 200)
  assert_eq(page.json(), [])
  let conflict = request(@http.Get, "/api/tasks?after_id=1&offset=0").send(app)
  assert_eq(conflict.status(), 400)
}

///|
async test "successful health probes tell intermediaries not to store them" {
  let conn = @db.Conn::memory()
  defer conn.close()
  let app = routes(conn, "unit-test")
  app.check()
  for (path, expected) in [("/livez", "ok"), ("/readyz", "ready")] {
    let response = request(@http.Get, path, auth=false).send(app)
    assert_eq(response.status(), 200)
    assert_eq(response.text(), expected)
    assert_eq(response.header_values("Cache-Control"), ["no-store"])
  }
}
