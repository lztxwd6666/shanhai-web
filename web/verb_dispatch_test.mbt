///|
/// Every verb helper must register and dispatch. A regression here would make a
/// whole method class silently 405, which is what the storage example exposed;
/// this pins the behaviour in the framework layer.

///|
async fn status_for(app : App, verb : @http.Method, path : String) -> Int32 {
  let h = @http.Headers::new()
  h.add("Host", "x")
  let req = Request::new(
    @http.Request::new(
      verb~,
      target=path,
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  app.handle(req).inner().status().code
}

///|
async test "put, post, patch, and delete routes all dispatch" {
  let app = App::new()
  let app = app.put("/r", _ => Response::no_content()) catch {
    _ => fail("put")
  }
  let app = app.post("/r", _ => Response::status(Response::text("x"), 201)) catch {
    _ => fail("post")
  }
  let app = app.patch("/r", _ => Response::status(Response::text("x"), 202)) catch {
    _ => fail("patch")
  }
  let app = app.delete("/r", _ => Response::no_content()) catch {
    _ => fail("delete")
  }
  let put = status_for(app, @http.Method::Put, "/r")
  assert_eq(put, 204)
  let post = status_for(app, @http.Method::Post, "/r")
  assert_eq(post, 201)
  let patch = status_for(app, @http.Method::Patch, "/r")
  assert_eq(patch, 202)
  let delete = status_for(app, @http.Method::Delete, "/r")
  assert_eq(delete, 204)
}

///|
async test "a route helper with a dynamic segment is matched" {
  let app = App::new()
  let app = app.put("/files/{key}", _ => Response::no_content()) catch {
    _ => fail("put")
  }
  let put = status_for(app, @http.Method::Put, "/files/hello.txt")
  assert_eq(put, 204)
  // A GET on a PUT-only path is 405 with the right Allow.
  let verb_status = status_for(app, @http.Method::Get, "/files/hello.txt")
  assert_eq(verb_status, 405)
}
