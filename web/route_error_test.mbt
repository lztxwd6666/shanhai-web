///|
/// A bad route pattern is a registration error, not an HTTP error. It used to
/// raise `HttpError::Internal`, a type whose whole purpose is to become a 500
/// response, at a moment when no request exists. `RouteError` is the boundary
/// CONVENTIONS.md §5 asks for.
test "a bad pattern raises RouteError at registration" {
  let app = App::new()
  let outcome = Result::Ok(
    app.route(Get, "no-leading-slash", _ => Response::text("x")),
  ) catch {
    e => Err(e)
  }
  match outcome {
    Ok(_) => fail("route() should have rejected the pattern")
    Err(RouteError::BadPattern(pattern~)) =>
      assert_eq(pattern, "no-leading-slash")
    Err(_) => fail("route() raised the wrong error type")
  }
}

///|
/// `check()` reports a deferred bad pattern with the same type.
test "check() raises RouteError for a deferred bad pattern" {
  let app = App::new()
  let app = app.try_route(Get, "also-bad", _ => Response::text("x"))
  let outcome = Result::Ok(app.check()) catch { e => Err(e) }
  match outcome {
    Ok(_) => fail("check() should have rejected the deferred pattern")
    Err(RouteError::BadPattern(pattern~)) => assert_eq(pattern, "also-bad")
    Err(_) => fail("check() raised the wrong error type")
  }
}

///|
test "group registration errors identify the full nested pattern" {
  let group = App::new().group("/api/").group("/v2/")
  let outcome = Result::Ok(
    group.route(Get, "/catalog/{", _ => Response::text("catalog")),
  ) catch {
    e => Err(e)
  }
  match outcome {
    Ok(_) => fail("route() should have rejected the pattern")
    Err(RouteError::BadPattern(pattern~)) =>
      assert_eq(pattern, "/api/v2/catalog/{")
    Err(_) => fail("route() raised the wrong error type")
  }
}

///|
test "deferred route errors distinguish identical patterns in sibling groups" {
  let app = App::new()
    .group("/books")
    .try_get("/catalog/{", _ => Response::text("books"))
    .done()
    .group("/music")
    .try_get("/catalog/{", _ => Response::text("music"))
    .done()
  assert_eq(app.invalid_patterns(), ["/books/catalog/{", "/music/catalog/{"])
  let outcome = Result::Ok(app.check()) catch { e => Err(e) }
  match outcome {
    Ok(_) => fail("check() should have rejected the deferred pattern")
    Err(RouteError::BadPattern(pattern~)) =>
      assert_eq(pattern, "/books/catalog/{")
    Err(_) => fail("check() raised the wrong error type")
  }
}
