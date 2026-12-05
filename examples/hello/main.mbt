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
  // Deployment configuration comes from the environment: SHANHAI_HOST,
  // SHANHAI_PORT, and the timeout/connection knobs. The fallback is a local
  // developer default, so `moon run examples/hello` needs no setup.
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8080),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}
