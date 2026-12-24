///|
fn limited_report(ip_store : @middleware.TokenBucketStore) -> @web.App {
  let now = 100UL
  guard @middleware.TokenBucket::new(capacity=1UL, interval=10UL, now~)
    is Some(start) else {
    abort("invalid fixture bucket")
  }
  let mut bucket = start
  @web.App::new()
  .wrap(@middleware.rate_limit_client_ip(store=ip_store, now=() => now))
  .wrap(
    @middleware.rate_limit(decide=_ => {
      let (next, accepted) = bucket.take(now~)
      bucket = next
      if accepted {
        @middleware.Allow
      } else {
        let retry = match next.next_admissible_tick(now~) {
          Some(tick) if tick - now <= 4294967295UL =>
            Some((tick - now).to_uint())
          _ => None
        }
        @middleware.Reject(retry)
      }
    }),
  )
  .try_get("/report", _ => @web.Response::text("ok"))
}

///|
let verifier : String =
  #|import http.client
  #|import sys
  #|
  #|def report():
  #|    conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|    try:
  #|        conn.request("GET", "/report")
  #|        response = conn.getresponse()
  #|        return response.status, response.getheader("Retry-After"), response.read(64)
  #|    finally:
  #|        conn.close()
  #|
  #|assert report() == (200, None, b"ok")
  #|status, retry, body = report()
  #|assert (status, retry) == (429, "10")
  #|assert body != b"ok"
  #|print("verified shared quota and Retry-After across two HTTP connections")

///|
async fn main {
  guard @middleware.TokenBucketStore::new(
      max_entries=2,
      capacity=2UL,
      interval=10UL,
    )
    is Some(ip_store) else {
    abort("invalid fixture store")
  }
  let app = limited_report(ip_store)
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", verifier, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
    })
  })
  // The two fresh connections spent both tokens in one IP bucket, although
  // the independent inner report policy declined the second request.
  assert_eq(ip_store.reclaim_full(now=110UL), 0)
  assert_eq(ip_store.reclaim_full(now=120UL), 1)
  println("verified one client IP bucket for both connections")
}
