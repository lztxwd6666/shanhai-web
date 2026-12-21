///|
fn route_layer_request(target : String) -> Request {
  Request::new(
    @http.Request::new(
      verb=@http.Get,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
fn recording_layer(name : String, seen : Array[String]) -> Layer {
  Layer::new(name, (req, next) => {
    seen.push(name + "-in")
    let response = next.call_or_error(req)
    seen.push(name + "-out")
    response
  })
}

///|
async test "app, nested group, and route layers run in one fixed order" {
  let seen : Array[String] = []
  let app = App::new()
    .wrap(recording_layer("app1", seen))
    .wrap(recording_layer("app2", seen))
  let outer = app.group("/api", layers=[recording_layer("g1", seen)])
  let inner = outer.group("/v2", layers=[recording_layer("g2", seen)])
  let app = inner
    .get(
      "/x",
      _ => {
        seen.push("handler")
        Response::text("ok")
      },
      layers=[recording_layer("r1", seen), recording_layer("r2", seen)],
    )
    .done()
  let response = app.handle(route_layer_request("/api/v2/x"))
  assert_eq(response.inner().status().code, 200)
  assert_eq(seen, [
    "app1-in", "app2-in", "g1-in", "g2-in", "r1-in", "r2-in", "handler", "r2-out",
    "r1-out", "g2-out", "g1-out", "app2-out", "app1-out",
  ])
}

///|
async test "route layers are isolated to the route that declared them" {
  let seen : Array[String] = []
  let app = App::new().get("/with", _ => Response::text("with"), layers=[
    recording_layer("route", seen),
  ]) catch {
    _ => fail("with")
  }
  let app = app.try_get("/without", _ => Response::text("without"))
  assert_eq(app.handle(route_layer_request("/with")).inner().status().code, 200)
  assert_eq(seen, ["route-in", "route-out"])
  seen.clear()
  assert_eq(
    app.handle(route_layer_request("/without")).inner().status().code,
    200,
  )
  assert_eq(seen, [])
}

///|
struct DenyAllGuard {}

///|
pub impl Guard for DenyAllGuard with fn check(_self, _req) {
  false
}

///|
async test "a rejecting guard skips that route's layers" {
  let seen : Array[String] = []
  let deny : &Guard = DenyAllGuard::{ }
  let app = App::new().try_get(
    "/guarded",
    _ => Response::text("ok"),
    guards=[deny],
    layers=[recording_layer("guarded", seen)],
  )
  assert_eq(
    app.handle(route_layer_request("/guarded")).inner().status().code,
    404,
  )
  assert_eq(seen, [])
}

///|
async test "try_route and nested groups carry route layers consistently" {
  let seen : Array[String] = []
  let app = App::new()
  let group = app.group("/api")
  let group = group.group("/v1", layers=[recording_layer("g", seen)])
  let app = group
    .try_post("/x", _ => Response::text("ok"), layers=[
      recording_layer("r", seen),
    ])
    .done()
  let request = Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/api/v1/x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let response = app.handle(request)
  assert_eq(response.inner().status().code, 200)
  assert_eq(seen, ["g-in", "r-in", "r-out", "g-out"])
}
