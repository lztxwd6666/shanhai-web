///|
/// HTTPS in the smallest form Shanhai supports: one route, a PEM certificate,
/// and a PEM key.
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello over TLS")) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let app = app.get("/health", _req => @web.Response::json({ "ok": true })) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8443),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  @server.run_tls(
    app,
    "server/tls/test_fixtures/cert.pem",
    "server/tls/test_fixtures/key.pem",
    config~,
  ) catch {
    err => eprintln("server error: \{err}")
  }
}
