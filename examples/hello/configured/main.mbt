///|
/// See the example README for explicit file and environment precedence.
async fn main {
  try {
    let config = hello_listener_config()
    let app = @web.App::new().try_get("/", _ => {
      @web.Response::text("hello, 山海")
    })
    @server.run_with(app, config~) catch {
      _ => raise Failure("listener startup failed; check bind address and port")
    }
  } catch {
    err => {
      eprintln("server error: " + err.to_string())
      @env.exit(1)
    }
  }
}
