///|
suberror AppHandlerErr {
  Boom(String)
}

///|
suberror AppMapperErr {
  Mapped(String)
}

///|
fn app_error_request(host : String?, target : String) -> Request {
  let headers = @http.Headers::new()
  if host is Some(value) {
    headers.add("Host", value)
  }
  Request::new(
    @http.Request::new(
      verb=@http.Get,
      target~,
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
fn app_error_body(response : Response) -> String {
  @utf8.decode_lossy(response.inner().body().bytes_of())
}

///|
async test "App on_error isolates JSON and text formats across apps and HostRouter" {
  let json_app = App::new()
    .on_error((_req, err) => {
      match err {
        AppHandlerErr::Boom(_) =>
          Some(Response::json({ "error": "a" }).status(418))
        _ => None
      }
    })
    .try_get("/boom", _ => raise AppHandlerErr::Boom("x"))
  let text_app = App::new()
    .on_error((_req, err) => {
      match err {
        AppHandlerErr::Boom(_) => Some(Response::text("b handled").status(422))
        _ => None
      }
    })
    .try_get("/boom", _ => raise AppHandlerErr::Boom("x"))
  let a = json_app.handle(app_error_request(Some("a.test"), "/boom"))
  assert_eq(a.inner().status().code, 418)
  assert_eq(app_error_body(a), "{\"error\":\"a\"}")
  let b = text_app.handle(app_error_request(Some("b.test"), "/boom"))
  assert_eq(b.inner().status().code, 422)
  assert_eq(app_error_body(b), "b handled")
  let router = HostRouter::new(json_app).with_host("b.test", text_app) catch {
    _ => fail("host route")
  }
  let via_a = router.handle(app_error_request(Some("a.test"), "/boom"))
  assert_eq(via_a.inner().status().code, 418)
  let via_b = router.handle(app_error_request(Some("b.test"), "/boom"))
  assert_eq(via_b.inner().status().code, 422)
  assert_eq(app_error_body(via_b), "b handled")
}

///|
async test "App formatter wins over the global mapper and None falls through" {
  register_error_mapper(fn(err) {
    match err {
      AppMapperErr::Mapped(_) =>
        Some(HttpError::Status(code=409, message="global conflict"))
      _ => None
    }
  })
  let global_only = App::new().try_get("/mapped", _ => {
    raise AppMapperErr::Mapped("x")
  })
  let mapped = global_only.handle(app_error_request(None, "/mapped"))
  assert_eq(mapped.inner().status().code, 409)
  assert_eq(app_error_body(mapped), "global conflict")

  let app_wins = App::new()
    .on_error((_req, err) => {
      match err {
        AppMapperErr::Mapped(_) =>
          Some(Response::text("app handled").status(422))
        _ => None
      }
    })
    .try_get("/mapped", _ => raise AppMapperErr::Mapped("x"))
  let handled = app_wins.handle(app_error_request(None, "/mapped"))
  assert_eq(handled.inner().status().code, 422)
  assert_eq(app_error_body(handled), "app handled")

  let falls_through = App::new()
    .on_error((_req, _err) => None)
    .try_get("/mapped", _ => raise AppMapperErr::Mapped("x"))
  let global = falls_through.handle(app_error_request(None, "/mapped"))
  assert_eq(global.inner().status().code, 409)
  assert_eq(app_error_body(global), "global conflict")
}

///|
async test "App formatter covers handlers, built-in errors, and middleware raises" {
  let app = App::new()
    .on_error((_req, err) => {
      match err {
        HttpError::BadRequest(_) =>
          Some(Response::json({ "error": "bad" }).status(400))
        HttpError::Forbidden(_) =>
          Some(Response::text("custom forbidden").status(403))
        _ => None
      }
    })
    .try_get("/bad", _ => raise HttpError::BadRequest("detail"))
    .try_get("/missing", _ => raise HttpError::NotFound("gone"))
    .try_get("/ok", _ => Response::text("ok"))
  let bad = app.handle(app_error_request(None, "/bad"))
  assert_eq(bad.inner().status().code, 400)
  assert_eq(app_error_body(bad), "{\"error\":\"bad\"}")
  let not_found = app.handle(app_error_request(None, "/missing"))
  assert_eq(not_found.inner().status().code, 404)
  assert_eq(app_error_body(not_found), "gone")
  let ok = app.handle(app_error_request(None, "/ok"))
  assert_eq(ok.inner().status().code, 200)

  let layer = Layer::new("boom", (_req, _next) => {
    raise HttpError::Forbidden("from layer")
  })
  let wrapped = App::new()
    .wrap(layer)
    .try_get("/layer", _ => Response::text("ok"))
  let wrapped = wrapped.on_error((_req, err) => {
    match err {
      HttpError::Forbidden(_) =>
        Some(Response::text("layer forbidden").status(403))
      _ => None
    }
  })
  let denied = wrapped.handle(app_error_request(None, "/layer"))
  assert_eq(denied.inner().status().code, 403)
  assert_eq(app_error_body(denied), "layer forbidden")
}

///|
async test "framework 404, 405, and OPTIONS bypass the App error formatter" {
  let calls = [0]
  let app = App::new()
    .on_error((_req, _err) => {
      calls[0] = calls[0] + 1
      Some(Response::text("formatted").status(500))
    })
    .try_get("/x", _ => Response::text("x"))
  assert_eq(
    app.handle(app_error_request(None, "/missing")).inner().status().code,
    404,
  )
  let post = Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(post).inner().status().code, 405)
  let options = Request::new(
    @http.Request::new(
      verb=@http.Options,
      target="/x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(app.handle(options).inner().status().code, 204)
  assert_eq(calls[0], 0)
}

///|
async test "formatter success keeps Internal detail log-only" {
  let app = App::new()
    .on_error((_req, _err) => {
      Some(Response::json({ "error": "generic" }).status(500))
    })
    .try_get("/secret", _ => raise HttpError::Internal("secret detail"))
  let req = app_error_request(None, "/secret")
  let response = app.handle(req)
  assert_eq(response.inner().status().code, 500)
  let body = app_error_body(response)
  assert_false(body.contains("secret detail"))
  assert_eq(req.extensions().get(ERROR_DETAIL_KEY), Some("secret detail"))
}

///|
async test "a raising formatter falls back to a safe 500 and keeps both details" {
  let app = App::new()
    .on_error((_req, _err) => raise Failure("formatter boom"))
    .try_get("/secret", _ => raise HttpError::Internal("original secret"))
  let req = app_error_request(None, "/secret")
  let response = app.handle(req)
  assert_eq(response.inner().status().code, 500)
  let body = app_error_body(response)
  assert_eq(body, "internal server error")
  assert_false(body.contains("original secret"))
  assert_false(body.contains("formatter boom"))
  let detail = req.extensions().get(ERROR_DETAIL_KEY).unwrap_or("")
  assert_true(detail.contains("original secret"), msg=detail)
  assert_true(detail.contains("formatter boom"), msg=detail)
}

///|
async test "App formatter covers route-layer raises" {
  let route_layer = Layer::new("route-boom", (_req, _next) => {
    raise HttpError::Forbidden("from route layer")
  })
  let app = App::new()
    .on_error((_req, err) => {
      match err {
        HttpError::Forbidden(_) =>
          Some(Response::text("route formatted").status(403))
        _ => None
      }
    })
    .try_get("/route", _ => Response::text("ok"), layers=[route_layer])
  let response = app.handle(app_error_request(None, "/route"))
  assert_eq(response.inner().status().code, 403)
  assert_eq(app_error_body(response), "route formatted")
}
