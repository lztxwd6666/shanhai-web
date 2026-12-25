///|
struct WorkerSlot {
  database : String
  mut busy : Bool
}

///|
async fn WorkerSlot::reserve(
  self : WorkerSlot,
  req : @web.Request,
) -> @web.Response {
  guard parse_units(req.param("units").unwrap_or("")) is Some(units) else {
    return @web.Response::text("invalid units").status(400)
  }
  let id = req.param("id")
  if id is Some(key) && !valid_id(key) {
    return @web.Response::text("invalid reservation ID").status(400)
  }
  self.admit(Reserve(units, id))
}

///|
async fn WorkerSlot::admit(self : WorkerSlot, op : Operation) -> @web.Response {
  guard !self.busy else {
    return @web.Response::text("busy")
      .status(503)
      .header("Cache-Control", "no-store")
  }
  self.busy = true
  defer {
    self.busy = false
  }
  run_worker(self.database, op).header("Cache-Control", "no-store")
}

///|
fn routes(database : String) -> @web.App {
  // A receipt uses a separate read-only connection to see committed state.
  let writer : WorkerSlot = { database, busy: false, }
  let reader : WorkerSlot = { database, busy: false, }
  @web.App::new()
  .try_get("/availability", _ => {
    @web.Response::text(
      if writer.busy || reader.busy {
        "busy"
      } else {
        "available"
      },
    )
  })
  .try_post("/reserve/{units}", req => writer.reserve(req))
  .try_post("/reservations/{id}/{units}", req => writer.reserve(req))
  .try_get("/reservations/{id}", req => {
    let id = req.param("id").unwrap_or("")
    guard valid_id(id) else {
      return @web.Response::text("invalid reservation ID").status(400)
    }
    reader.admit(Receipt(id))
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
  let code = match @env.args() {
    [_, "--reserve-worker", database, raw] =>
      reserve_worker(database, raw, None)
    [_, "--reserve-worker", database, raw, id] if valid_id(id) =>
      reserve_worker(database, raw, Some(id))
    [_, "--receipt-worker", database, id] if valid_id(id) =>
      receipt_worker(database, id) catch {
        _ => 70
      }
    [_, "--check-worker", database] => check_worker(database) catch { _ => 70 }
    [_, database] => {
      if startup_ready(database) {
        return serve(database)
      }
      eprintln("expected an initialized WAL reservation database (schema.sql)")
      1
    }
    _ => 64
  }
  @env.exit(code)
}
