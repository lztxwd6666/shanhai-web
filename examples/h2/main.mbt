///|
/// A cleartext HTTP/2 server used to verify multiplexing: `/slow` waits, `/fast`
/// answers immediately. If dispatch were serial, `/fast` could only complete
/// after `/slow`.
async fn main {
  let app = @web.App::new()
  let app = app.get("/slow", _ => {
    // The handler is async, so this sleep runs inside the stream's own task.
    @async.sleep(200)
    @web.Response::text("slow")
  }) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let app = app.get("/fast", _ => @web.Response::text("fast")) catch {
    _ => return
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8084),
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
