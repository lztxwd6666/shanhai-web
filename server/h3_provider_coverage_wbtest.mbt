///|
/// Opt in to a real provider-backed root exchange with a separate coverage report.
async test "provider-backed authenticated HTTP3 root coverage" {
  guard @env.get_env_var("SHANHAI_H3_COVERAGE_CERT_DIR") is Some(dir) else {
    return
  }
  require_h3_provider()
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::text("hello over h3")
  })
  let outcomes : Array[(String, String, String, Int32)] = []
  let config = Config::new(host="127.0.0.1", port=0)
    .max_connections(1)
    .request_observer(outcome => {
      outcomes.push(
        (outcome.outcome.label(), outcome.verb, outcome.path, outcome.status),
      )
    })
  let udp = bind_h3_listener("127.0.0.1", 0)
  defer udp.close()
  let quiche = prepare_h3_config(
    dir + "/server.pem",
    dir + "/server.key",
    config,
  )
  defer quiche.close()
  let draining = @ref.Ref(false)
  let peer =
    #|import asyncio, sys
    #|from pathlib import Path
    #|sys.path.insert(0, "scripts/load")
    #|from h3_smoke import check_http3
    #|asyncio.run(asyncio.wait_for(check_http3(int(sys.argv[1]), Path(sys.argv[2]), root_only=True), 8))
  @async.with_timeout(12_000, () => {
    @async.with_task_group(group => {
      let owner = group.spawn(no_wait=true, () => {
        serve_bound_h3(_ => app, udp, quiche, config, draining)
      })
      let result = @process.run(
        "python3",
        ["-B", "-c", peer, udp.port().to_string(), dir + "/ca.pem"],
        cancel_handler=@process.hard_cancel(),
      )
      draining.val = true
      owner.wait()
      assert_eq(result.exit_code, 0)
      assert_eq(outcomes, [("completed", "GET", "/", 200)])
    })
  })
}
