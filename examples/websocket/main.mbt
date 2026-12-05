///|
/// A WebSocket echo server with `permessage-deflate`.
///
/// Run it:
///
/// ```text
/// moon run examples/websocket --target native
/// ```
///
/// Then connect with any client; a browser, `websocat`, or the Python
/// `websockets` library all work. The server accepts compression when offered,
/// so a client that asks for `permessage-deflate` gets it.
async fn main {
  let app = @web.App::new()
  let app = app.get("/ws", req => {
    let key = @ws.validate(req) catch {
      @ws.UpgradeError::NotGet =>
        return @web.Response::text("GET required").status(400)
      _ => return @web.Response::text("not a websocket upgrade").status(400)
    }
    // The client may offer compression; accept it when it does.
    let deflate = @ws.negotiate(req)
    @ws.accept(req, key, deflate?, async fn(conn) {
      // Echo every message until the peer closes.
      while conn.recv() is Some(message) {
        match message.opcode {
          @ws.Opcode::Text =>
            conn.send_text_compressed(@utf8.decode_lossy(message.payload))
          _ => conn.send_binary(message.payload)
        }
      }
    })
  }) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8083),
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
