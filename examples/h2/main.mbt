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
  let app = app.try_post("/echo", req => @web.Response::bytes(req.body()))
  // On HTTP/2, the client can read this response while its request remains
  // open. One read need not correspond to one client write.
  let app = app.try_post(
    "/duplex",
    req => {
      guard req.body_stream() is Some(body) else {
        return @web.Response::text("missing request stream").status(500)
      }
      @web.Response::stream(async fn(sink) {
        while body.read() is Some(bytes) {
          @web.BodySink::write(sink, bytes)
        }
      })
    },
    streaming=true,
  )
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
