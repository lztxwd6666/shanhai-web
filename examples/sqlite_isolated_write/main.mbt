///|
/// Only a canonical integer and an application-owned path cross the process
/// boundary. The worker never receives a connection, callback or SQL string.
async fn isolated_reservation(
  database : String,
  units : Int32,
) -> @web.Response {
  let result = @async.with_timeout_opt(4000, () => {
    @process.run(
      "/proc/self/exe",
      ["--reserve-worker", database, units.to_string()],
      inherit_env=false,
      stdin=Empty,
      stdout=Discard,
      stderr=Discard,
      cancel_handler=@process.hard_cancel(),
    )
  })
  match result {
    None => @web.Response::text("outcome unknown").status(504)
    Some(worker) =>
      match worker.exit_code {
        0 => @web.Response::text("reserved")
        10 => @web.Response::text("declined").status(409)
        _ => @web.Response::text("outcome unknown").status(500)
      }
  }
}

///|
fn routes(database : String) -> @web.App {
  let mut busy = false
  @web.App::new()
  .try_get("/availability", _ => {
    @web.Response::text(if busy { "busy" } else { "available" })
  })
  .try_post("/reserve/{units}", req => {
    guard parse_units(req.param("units").unwrap_or("")) is Some(units) else {
      return @web.Response::text("invalid units").status(400)
    }
    guard !busy else { return @web.Response::text("busy").status(503) }
    busy = true
    defer {
      busy = false
    }
    isolated_reservation(database, units)
  })
}

///|
async fn serve(database : String) -> Unit {
  let app = routes(database)
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  @stdio.stdout.text.write_string(listener.local_addr().to_string() + "\n")
  @server.serve_forever(app, listener, @server.Config::new())
}

///|
async fn main {
  match @env.args() {
    [_, "--reserve-worker", database, raw] => {
      guard parse_units(raw) is Some(units) else { @env.exit(64) }
      let code = settle(database, units) catch { _ => 70 }
      @env.exit(code)
    }
    [_, database] => serve(database)
    _ => fail("expected a disposable SQLite database path")
  }
}
