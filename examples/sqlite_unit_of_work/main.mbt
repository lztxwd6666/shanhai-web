///|
fn pool_counts(pool : @db.Pool) -> String {
  "\{pool.live_count()}/\{pool.idle_count()}"
}

///|
fn stage_bonus(conn : @db.Conn) -> String raise {
  conn.transaction_decide(conn => {
    let bonus = conn.prepare("INSERT INTO bonuses (quantity) VALUES (?)")
    defer bonus.finalize()
    bonus.execute([@db.Integer(1L)])
    let eligible = conn.prepare(
      "SELECT 1 FROM inventory WHERE id = ? AND quantity >= ?",
    )
    defer eligible.finalize()
    if eligible.first([@db.Integer(1L), @db.Integer(3L)]) is Some(_) {
      @db.Commit("bonus accepted")
    } else {
      @db.Rollback("bonus declined")
    }
  })
}

///|
fn reserve(
  pool : @db.Pool,
  conn : @db.Conn,
) -> @db.TransactionDecision[@web.Response] raise {
  // Stage a receipt before deciding whether stock permits this reservation.
  let receipt = conn.prepare("INSERT INTO receipts (quantity) VALUES (?)")
  defer receipt.finalize()
  receipt.execute([@db.Integer(2L)])
  let stock = conn.prepare(
    "UPDATE inventory SET quantity = quantity - ? WHERE id = ? AND quantity >= ?",
  )
  defer stock.finalize()
  stock.execute([@db.Integer(2L), @db.Integer(1L), @db.Integer(2L)])
  let counts = pool_counts(pool)
  if conn.changes() == 1L {
    @db.Commit(
      @web.Response::text("reserved " + counts + "; " + stage_bonus(conn)),
    )
  } else {
    @db.Rollback(@web.Response::text("declined " + counts))
  }
}

///|
async fn main {
  guard @env.args() is [_, database, peer] else {
    fail("expected disposable database and verifier path")
  }
  let pool = @db.Pool::new(path=database, max_size=1)
  defer pool.close()
  let app = @web.App::new()
    .try_get("/pool", _ => @web.Response::text(pool_counts(pool)))
    .try_post(
      "/reserve",
      @integrations.sqlite_transaction_handler(pool, (_, conn) => {
        reserve(pool, conn)
      }),
    )
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(8000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", peer, "--peer", address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
    })
  })
}
