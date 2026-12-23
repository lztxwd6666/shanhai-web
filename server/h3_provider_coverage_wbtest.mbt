///|
/// Opt in to a real provider-backed root exchange with a separate coverage report.
async test "provider-backed authenticated HTTP3 root coverage" {
  guard @env.get_env_var("SHANHAI_H3_COVERAGE_CERT_DIR") is Some(dir) else {
    return
  }
  let app = @web.App::new().try_get("/", _ => {
    @web.Response::text("hello over h3")
  })
  h3_provider_coverage_exchange(dir, app, "root", [
    ("completed", "GET", "/", 200),
  ])
}

///|
async test "provider-backed authenticated HTTP3 streamed form coverage" {
  guard @env.get_env_var("SHANHAI_H3_COVERAGE_CERT_DIR") is Some(dir) else {
    return
  }
  let app = @web.App::new().try_post(
    "/catalog/streamed-comparison",
    req => {
      assert_true(req.body_stream() is Some(_))
      let titles = req.form_stream(limit=512L).get_all("item")
      assert_eq(titles, ["Café & Tea", "Field Notes"])
      let receipt : Json = {
        "titles": Json::array(titles.map(Json::string)),
        "count": Json::number(titles.length().to_double()),
      }
      @web.Response::json(receipt)
    },
    streaming=true,
    body_limit=512L,
  )
  h3_provider_coverage_exchange(dir, app, "streamed-comparison", [
    ("completed", "POST", "/catalog/streamed-comparison", 200),
  ])
}

///|
async test "provider-backed authenticated HTTP3 grouped response coverage" {
  guard @env.get_env_var("SHANHAI_H3_COVERAGE_CERT_DIR") is Some(dir) else {
    return
  }
  let app = @web.App::new().try_get("/grouped-response", _ => {
    @web.Response::stream(
      async fn(sink) {
        @async.with_task_group(group => {
          let apple = group.spawn(() => sink.write(b"apple\n"))
          let pear = group.spawn(() => sink.write(b"pear\n"))
          apple.wait()
          pear.wait()
        })
        sink.end()
      },
      length=11L,
    ).header("Content-Type", "text/plain")
  })
  h3_provider_coverage_exchange(dir, app, "grouped-response", [
    ("completed", "GET", "/grouped-response", 200),
  ])
}

///|
async test "provider-backed authenticated HTTP3 preferences coverage" {
  guard @env.get_env_var("SHANHAI_H3_COVERAGE_CERT_DIR") is Some(dir) else {
    return
  }
  let app = @web.App::new()
    .try_get("/preferences/defaults", _ => {
      @web.Response::text("preferences initialized")
      .set_cookie("lang=zh; Path=/preferences")
      .set_cookie("theme=dark; Path=/preferences")
    })
    .try_get("/preferences", req => {
      let lang = req.cookie("lang").unwrap_or("unset")
      let theme = req.cookie("theme").unwrap_or("unset")
      @web.Response::text("lang=\{lang}; theme=\{theme}")
    })
  h3_provider_coverage_exchange(dir, app, "preferences", [
    ("completed", "GET", "/preferences/defaults", 200),
    ("completed", "GET", "/preferences", 200),
  ])
}

///|
async fn h3_provider_coverage_exchange(
  dir : String,
  app : @web.App,
  scenario : String,
  expected : Array[(String, String, String, Int32)],
) -> Unit {
  require_h3_provider()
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
    #|mode = sys.argv[3]
    #|assert mode in ("root", "streamed-comparison", "grouped-response", "preferences")
    #|asyncio.run(asyncio.wait_for(check_http3(int(sys.argv[1]), Path(sys.argv[2]), root_only=mode=="root", streamed_comparison_one=mode=="streamed-comparison", grouped_response_only=mode=="grouped-response", preferences_only=mode=="preferences"), 8))
  @async.with_timeout(12_000, () => {
    @async.with_task_group(group => {
      let owner = group.spawn(no_wait=true, () => {
        serve_bound_h3(_ => app, udp, quiche, config, draining)
      })
      let result = @process.run(
        "python3",
        ["-B", "-c", peer, udp.port().to_string(), dir + "/ca.pem", scenario],
        cancel_handler=@process.hard_cancel(),
      )
      draining.val = true
      owner.wait()
      assert_eq(result.exit_code, 0)
      assert_eq(outcomes, expected)
    })
  })
}
