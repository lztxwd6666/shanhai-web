///|
/// Proves the shared-state story that exists today: a handler is a closure, so
/// it can capture a `&Trait` and every route sees the same mutable value.
struct Counter {
  mut hits : Int32
}

///|
pub(open) trait CounterStore {
  fn incr(self : Self) -> Int32
}

///|
pub impl CounterStore for Counter with fn incr(self) {
  self.hits = self.hits + 1
  self.hits
}

///|
async test "handlers share state through a captured trait object" {
  let store = Counter::{ hits: 0, }
  let shared : &CounterStore = store
  let app = App::new()
  let app = app.get("/a", _ => {
    Response::text(CounterStore::incr(shared).to_string())
  }) catch {
    _ => fail("route a")
  }
  let app = app.get("/b", _ => {
    Response::text(CounterStore::incr(shared).to_string())
  }) catch {
    _ => fail("route b")
  }
  let h = @http.Headers::new()
  ignore(
    app.handle(
      Request::new(
        @http.Request::new(
          verb=@http.Method::Get,
          target="/a",
          version=@http.Http11,
          headers=h,
          body=b"",
        ),
        [],
      ),
    ),
  )
  ignore(
    app.handle(
      Request::new(
        @http.Request::new(
          verb=@http.Method::Get,
          target="/b",
          version=@http.Http11,
          headers=h,
          body=b"",
        ),
        [],
      ),
    ),
  )
  assert_eq(store.hits, 2)
}
