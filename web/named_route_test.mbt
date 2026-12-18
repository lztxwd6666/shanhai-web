///|
async test "a named grouped route reverses and matches ordinary decoded values" {
  let registered = App::new()
    .group("/catalog")
    .get("/books/{title}/", req => Response::text(req.param("title").unwrap()))
    .done()
  let named = registered.name_route(
    "book",
    @http.Get,
    "/catalog/books/{title}/",
  )
  let named = named.try_get("/health", _ => Response::text("ready"))
  let path = named.url_for("book", params=Map([("title", "Café 7")]))
  assert_eq(path, "/catalog/books/Caf%C3%A9%207/")
  let req = Request::new(
    @http.Request::new(
      verb=@http.Get,
      target=path,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let response = named.handle(req).inner()
  assert_eq(response.status().code, 200)
  assert_eq(response.body().bytes_of(), @utf8.encode("Café 7"))
  let original_has_name = try {
    ignore(registered.url_for("book"))
    true
  } catch {
    NamedRouteError::UnknownName(_) => false
    err => raise err
  }
  assert_false(original_has_name)
}

///|
test "named reverse routing reports missing and unexpected values" {
  let app = App::new()
    .try_get("/notes/{id}", _ => Response::text("note"))
    .name_route("note", @http.Get, "/notes/{id}")
  let missing = try {
    ignore(app.url_for("note"))
    None
  } catch {
    NamedRouteError::MissingParameter(name) => Some(name)
    err => raise err
  }
  assert_eq(missing, Some("id"))
  let unexpected = try {
    ignore(app.url_for("note", params=Map([("id", "7"), ("page", "1")])))
    None
  } catch {
    NamedRouteError::UnexpectedParameter(name) => Some(name)
    err => raise err
  }
  assert_eq(unexpected, Some("page"))
}

///|
test "named static routes do not overwrite bindings or change method identity" {
  let app = App::new()
    .try_get("/about", _ => Response::text("about"))
    .try_get("/contact", _ => Response::text("contact"))
    .name_route("info", @http.Get, "/about")
  let collision = try {
    ignore(app.name_route("info", @http.Get, "/contact"))
    false
  } catch {
    NamedRouteError::DuplicateName("info") => true
    err => raise err
  }
  assert_true(collision)
  assert_eq(app.url_for("info"), "/about")
  let wrong_method = try {
    ignore(app.name_route("post-info", @http.Post, "/about"))
    false
  } catch {
    NamedRouteError::UnregisteredRoute(verb="POST", pattern="/about") => true
    err => raise err
  }
  assert_true(wrong_method)
}

///|
test "root paths reverse while catch-all naming is explicitly deferred" {
  let app = App::new()
    .try_get("/", _ => Response::text("home"))
    .try_get("/assets/{path:*}", _ => Response::text("asset"))
    .name_route("home", @http.Get, "/")
  assert_eq(app.url_for("home"), "/")
  let deferred = try {
    ignore(app.name_route("assets", @http.Get, "/assets/{path:*}"))
    false
  } catch {
    NamedRouteError::UnsupportedCatchAll("assets") => true
    err => raise err
  }
  assert_true(deferred)
}

///|
async test "named reverse routing checks constrained captures" {
  let app = App::new()
    .try_get("/notes/{id:\\d+}", req => Response::text(req.param("id").unwrap()))
    .name_route("note", @http.Get, "/notes/{id:\\d+}")
  assert_eq(app.url_for("note", params=Map([("id", "42")])), "/notes/42")
  let invalid = try {
    ignore(app.url_for("note", params=Map([("id", "4x")])))
    false
  } catch {
    NamedRouteError::InvalidParameter("id") => true
    err => raise err
  }
  assert_true(invalid)
  let req = Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/notes/42",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(req).inner().status().code, 200)
  let miss = Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/notes/4x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(miss).inner().status().code, 404)
}
