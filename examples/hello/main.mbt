///|
/// The smallest possible Shanhai service: one route, one response.
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello, 山海")) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let app = app.get("/users/{id}", req => {
    @web.Response::json({
      "id": req.param("id").unwrap_or(""),
      "greeting": "welcome",
    })
  }) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let config = @server.Config::new(host="127.0.0.1", port=8080)
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}
