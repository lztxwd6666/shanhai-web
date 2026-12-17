///|
async test "HTTP/1 host connection selects an app per request before body limits" {
  let default_app = @web.App::new().try_get("/catalog", _ => {
    @web.Response::text("default-catalog")
  })
  let books = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("books-catalog"))
    .try_post("/submit", req => @web.Response::bytes(req.body()), body_limit=3L)
  let router = @web.HostRouter::new(default_app).with_host(
    "books.example", books,
  )
  let transport = ScriptedTransport::new(
    b"GET /catalog HTTP/1.1\r\nHost: books.example\r\n\r\nGET /catalog HTTP/1.1\r\nHost: music.example\r\n\r\nPOST /submit HTTP/1.1\r\nHost: books.example\r\nContent-Length: 4\r\n\r\nbook",
  )
  let conn = Connection::new(transport)
  defer conn.close()
  serve_host_connection(router, conn, Config::new())
  let text = @utf8.decode_lossy(transport.written())
  assert_true(text.contains("books-catalogHTTP/1.1 200"))
  assert_true(text.contains("default-catalogHTTP/1.1 413"))
}

///|
async test "HTTP/1 route misses on a registered host do not use the default app" {
  let default_app = @web.App::new().try_get("/catalog", _ => {
    @web.Response::text("default-catalog")
  })
  let books = @web.App::new().try_get("/shelf", _ => {
    @web.Response::text("books-shelf")
  })
  let router = @web.HostRouter::new(default_app).with_host(
    "books.example", books,
  )
  let transport = ScriptedTransport::new(
    b"GET /catalog HTTP/1.1\r\nHost: books.example\r\n\r\nGET /catalog HTTP/1.1\r\nHost: music.example\r\n\r\n",
  )
  let conn = Connection::new(transport)
  defer conn.close()
  serve_host_connection(router, conn, Config::new())
  let response = @utf8.decode_lossy(transport.written())
  assert_true(response.has_prefix("HTTP/1.1 404 "))
  assert_true(response.contains("HTTP/1.1 200 "))
  assert_true(response.has_suffix("default-catalog"))
}
