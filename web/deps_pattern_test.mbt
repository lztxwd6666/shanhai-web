///|
/// The recommended shared-dependency pattern, spelled out end to end so it is
/// discoverable rather than folklore: one trait object, captured by a route
/// factory, injected into every handler.
pub(open) trait Deps {
  fn greeting(self : Self) -> String
  fn bump(self : Self) -> Unit
}

///|
struct TestDeps {
  mut calls : Int32
}

///|
pub impl Deps for TestDeps with fn greeting(_self) {
  "hi"
}

///|
pub impl Deps for TestDeps with fn bump(self) {
  self.calls = self.calls + 1
}

///|
/// A route factory: the dependency arrives as a parameter, so a test supplies
/// a fake and nothing is global.
fn routes(deps : &Deps) -> App {
  let app = App::new()
  let app = app.get("/hello", _ => Response::text(Deps::greeting(deps))) catch {
    _ => return app
  }
  let app = app.get("/count", _ => {
    Deps::bump(deps)
    Response::text("ok")
  }) catch {
    _ => return app
  }
  app
}

///|
async test "route factory injects a dependency" {
  let deps = TestDeps::{ calls: 0, }
  let app = routes(deps)
  let h = @http.Headers::new()
  let hello = app.handle(
    Request::new(
      @http.Request::new(
        verb=@http.Method::Get,
        target="/hello",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(@utf8.decode_lossy(hello.inner().body().bytes_of()), "hi")
  ignore(
    app.handle(
      Request::new(
        @http.Request::new(
          verb=@http.Method::Get,
          target="/count",
          version=@http.Http11,
          headers=h,
          body=b"",
        ),
        [],
      ),
    ),
  )
  assert_eq(deps.calls, 1)
}
