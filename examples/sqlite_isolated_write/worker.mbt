///|
enum Operation {
  Reserve(Int32, String?)
  Receipt(String)
}

///|
fn Operation::args(self : Operation, database : String) -> Array[String] {
  match self {
    Reserve(n, None) => ["--reserve-worker", database, n.to_string()]
    Reserve(n, Some(id)) => ["--reserve-worker", database, n.to_string(), id]
    Receipt(id) => ["--receipt-worker", database, id]
  }
}

///|
fn receipt_response(id : String, units : Int32) -> @web.Response {
  @web.Response::text("reserved " + id + " " + units.to_string())
}

///|
/// Only the read worker emits output: at most three ASCII digits after
/// validating the persisted quantity. The writer emits no stdout.
async fn run_worker(database : String, op : Operation) -> @web.Response {
  let result = @async.with_timeout_opt(4000, () => {
    @process.run(
      "/proc/self/exe",
      op.args(database),
      inherit_env=false,
      stdin=Empty,
      stdout=if op is Receipt(_) { Collect } else { Discard },
      stderr=Discard,
      cancel_handler=@process.hard_cancel(),
    )
  })
  guard result is Some(worker) else {
    return @web.Response::text("outcome unknown").status(504)
  }
  match (worker.exit_code, op) {
    (0, Reserve(_, None)) => @web.Response::text("reserved")
    (0, Reserve(n, Some(id))) => receipt_response(id, n)
    (0, Receipt(id)) => {
      guard parse_units(worker.stdout_text()) is Some(n) else {
        return @web.Response::text("invalid receipt").status(500)
      }
      receipt_response(id, n)
    }
    (10, Reserve(_, _)) => @web.Response::text("declined").status(409)
    (11, Reserve(_, _)) =>
      @web.Response::text("reservation ID conflict").status(409)
    (12, Receipt(_)) => @web.Response::text("no committed receipt").status(404)
    _ => @web.Response::text("outcome unknown").status(500)
  }
}

///|
fn reserve_worker(database : String, raw : String, id : String?) -> Int32 {
  guard parse_units(raw) is Some(units) else { return 64 }
  settle(database, units, id) catch {
    _ => 70
  }
}

///|
async fn receipt_worker(database : String, id : String) -> Int32 {
  let conn = @db.Conn::open_read_only(path=database)
  defer conn.close()
  guard saved_units(conn, id) is Some(n) else { return 12 }
  @stdio.stdout.text.write_string(n.to_string())
  0
}
