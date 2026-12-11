///|
/// White-box tests for the startup route check.
///
/// `run_tls` and `run_h3` are declared `-> Unit`, so a blackbox caller cannot
/// recover the `StartError` payload. `require_valid_routes` is the single place
/// where `App::check`'s message becomes a `StartError`, so forwarding is tested
/// here directly.

///|
/// The `StartError` text, or "" when the table is servable.
fn rcv_message(app : @web.App) -> String {
  try {
    require_valid_routes(app)
    ""
  } catch {
    StartError(message) => message
  }
}

///|
test "the helper forwards an invalid-pattern message" {
  let app = @web.App::new()
  let app = app.try_route(@http.Method::Get, "bad-pattern", _ => {
    @web.Response::text("x")
  })
  assert_eq(rcv_message(app), "invalid route patterns: bad-pattern")
}

///|
test "the helper forwards an unreachable message" {
  let app = @web.App::new()
  let app = app.get("/dup", _ => @web.Response::text("a")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/dup", _ => @web.Response::text("b")) catch {
    _ => fail("route 2")
  }
  assert_eq(
    rcv_message(app),
    "unreachable route registrations: GET /dup is unreachable: /dup (registered earlier, no guards) matches every request it would",
  )
}

///|
test "the helper accepts a servable table" {
  let app = @web.App::new()
  let app = app.get("/ok", _ => @web.Response::text("ok")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/ok/{id}", _ => @web.Response::text("id")) catch {
    _ => fail("route 2")
  }
  assert_eq(rcv_message(app), "")
}
