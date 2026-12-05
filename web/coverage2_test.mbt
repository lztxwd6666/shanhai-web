///|
async test "app wrap order" {
  let seen = []
  let layer_a = Layer::new("a", (req, next) => {
    seen.push("a-in")
    let r = next.call_or_error(req)
    seen.push("a-out")
    r
  })
  let layer_b = Layer::new("b", (req, next) => {
    seen.push("b-in")
    let r = next.call_or_error(req)
    seen.push("b-out")
    r
  })
  let app = App::new()
  let app = app.get("/", _req => {
    seen.push("handler")
    Response::text("ok")
  }) catch {
    _ => fail("route")
  }
  let app = app.wrap(layer_a).wrap(layer_b)
  let h = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let _ = app.handle(req)
  assert_eq(seen, ["a-in", "b-in", "handler", "b-out", "a-out"])
}
