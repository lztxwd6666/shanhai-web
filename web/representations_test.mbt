///|
async test "representation handler runs only the selected response policy and adds Vary" {
  let calls : Array[String] = []
  let configured : Array[(String, Handler)] = [
    (
      "application/json",
      _ => {
        calls.push("json")
        Response::json("report").vary("*")
      },
    ),
    (
      "text/html",
      _ => {
        calls.push("html")
        Response::html("<p>Report</p>").status(202).vary("Accept-Language")
      },
    ),
  ]
  let report = representations(configured)
  let with_fallback = representations(configured, fallback=_ => {
    calls.push("fallback")
    Response::text("choose a report format").status(400).vary("Origin")
  })
  configured.clear()
  let app = App::new()
    .try_get("/report", report)
    .try_get("/custom", with_fallback)
  for
    (target, offer, status, vary, content_type) in [
      (
        "/report",
        "text/html",
        202,
        "Accept-Language, Accept",
        Some("text/html; charset=utf-8"),
      ),
      ("/report", "application/json", 200, "*", Some("application/json")),
      ("/report", "image/png", 406, "Accept", None),
      ("/custom", "image/png", 400, "Origin, Accept", None),
    ] {
    let headers = @http.Headers::new()
    headers.add("Accept", offer)
    let req = Request::new(
      @http.Request::new(verb=Get, target~, version=Http11, headers~, body=b""),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(response.headers().get("Vary"), Some(vary))
    if content_type is Some(expected) {
      assert_eq(response.headers().get("Content-Type"), Some(expected))
    }
  }
  assert_eq(calls, ["html", "json", "fallback"])
}

///|
test "duplicate representation offers are reported at configuration time" {
  let respond : Handler = _ => Response::html("report")
  let duplicate = try {
    ignore(representations([("text/html", respond), ("TEXT/HTML", respond)]))
    false
  } catch {
    RepresentationError::DuplicateOffer("TEXT/HTML") => true
    err => raise err
  }
  assert_true(duplicate)
}

///|
fn representation_request(offer : String) -> Request {
  let headers = @http.Headers::new()
  headers.add("Accept", offer)
  Request::new(
    @http.Request::new(
      verb=Get,
      target="/preview",
      version=Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
async test "representation errors retain Accept Vary at the default error boundary" {
  let handler = representations([
    ("text/html", _ => Response::html("<p>Preview</p>")),
    ("text/plain", _ => raise HttpError::NotFound("receipt unavailable")),
  ])
  let app = App::new().try_get("/preview", handler)
  let html = app.handle(representation_request("text/html")).inner()
  assert_eq(html.status().code, 200)
  assert_eq(html.headers().get_all("Vary"), ["Accept"])
  let req = representation_request("text/plain")
  let unavailable = app.handle(req).inner()
  assert_eq(unavailable.status().code, 404)
  assert_eq(unavailable.body().bytes_of(), b"receipt unavailable")
  assert_eq(unavailable.headers().get_all("Vary"), ["Accept"])

  // A mapped error consumes the request-local marker; a later service call
  // using this in-process Request does not inherit negotiated error metadata.
  let plain = Service::new("unrelated", _ => raise HttpError::NotFound("plain"))
  let response = plain.call_or_error(req)
  assert_eq(response.inner().headers().get_all("Vary"), [])
}

///|
async test "representation errors preserve a custom formatter and its Vary policy" {
  let handler = representations(
    [
      ("text/plain", _ => raise HttpError::BadRequest("receipt needs edition")),
      ("application/json", _ => raise HttpError::NotFound("json unavailable")),
    ],
    fallback=_ => raise HttpError::NotFound("no preview format"),
  )
  let app = App::new()
    .on_error((_req, err) => {
      match err {
        HttpError::BadRequest("receipt needs edition") =>
          Some(Response::json("choose an edition").status(400).vary("Origin"))
        HttpError::NotFound("no preview format") =>
          Some(Response::text("format unavailable").status(404).vary("Origin"))
        HttpError::NotFound("json unavailable") =>
          Some(Response::text("json unavailable").status(404).vary("*"))
        _ => None
      }
    })
    .try_get("/preview", handler)
  let bad = app.handle(representation_request("text/plain")).inner()
  assert_eq(bad.status().code, 400)
  assert_eq(bad.body().bytes_of(), b"\"choose an edition\"")
  assert_eq(bad.headers().get_all("Vary"), ["Origin, Accept"])
  let unavailable = app.handle(representation_request("image/png")).inner()
  assert_eq(unavailable.status().code, 404)
  assert_eq(unavailable.body().bytes_of(), b"format unavailable")
  assert_eq(unavailable.headers().get_all("Vary"), ["Origin, Accept"])
  let wildcard = app.handle(representation_request("application/json")).inner()
  assert_eq(wildcard.status().code, 404)
  assert_eq(wildcard.headers().get_all("Vary"), ["*"])
}

///|
async test "nested representation error mapping does not tag an unrelated error" {
  let negotiated = representations([
    ("text/plain", _ => raise HttpError::NotFound("receipt unavailable")),
  ])
  let inner = Service::new("negotiated", negotiated)
  let unrelated = Service::new("other", _ => {
    raise HttpError::BadRequest("different error")
  })
  let outer = Service::new("outer", req => {
    // Different Request copies in the same request share the annotation.
    let recovered = inner.call_or_error(req.with_header("X-Visit", "preview"))
    assert_eq(recovered.inner().headers().get_all("Vary"), ["Accept"])
    let different = unrelated.call_or_error(req)
    assert_eq(different.inner().headers().get_all("Vary"), [])
    recovered
  })
  let req = representation_request("text/plain")
  assert_eq(outer.call_or_error(req).inner().headers().get_all("Vary"), [
    "Accept",
  ])

  let recovered_then_other = Service::new("recover", req => {
    let _ = inner.call(req) catch {
      HttpError::NotFound(_) => Response::text("recovered")
      err => raise err
    }
    // Preserve the framework's original error identity. This error did not
    // come from representation selection and must not get its Vary metadata.
    raise HttpError::BadRequest("different error")
  })
  let response = recovered_then_other.call_or_error(
    representation_request("text/plain"),
  )
  assert_eq(response.inner().status().code, 400)
  assert_eq(response.inner().headers().get_all("Vary"), [])
}

///|
async test "a previous direct handler call cannot tag a fresh service boundary" {
  let unavailable = HttpError::NotFound("receipt unavailable")
  let handler = representations([("text/plain", _ => raise unavailable)])
  let req = representation_request("text/plain")
  let _ = handler(req) catch {
    HttpError::NotFound(_) => Response::text("recovered outside the service")
    err => raise err
  }
  // Even deliberately reusing the same error object does not carry a stale
  // annotation across separate service calls.
  let unrelated = Service::new("unrelated", _ => raise unavailable)
  let result = unrelated.call_or_error(req).inner()
  assert_eq(result.status().code, 404)
  assert_eq(result.headers().get_all("Vary"), [])
}

///|
async test "independent concurrent services sharing a request keep separately scoped error variation" {
  let failed : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let continue_call : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let handler = representations([
    ("text/plain", _ => raise HttpError::NotFound("receipt unavailable")),
  ])
  let waiting = Service::new("negotiated", req => {
    req.extensions().set("negotiated-seen", "yes")
    let attempted = Ok(handler(req)) catch { err => Err(err) }
    match attempted {
      Ok(response) => response
      Err(err) => {
        // The application observes the original error and legitimately
        // suspends before propagating it to the ordinary service boundary.
        failed.put(())
        continue_call.get()
        raise err
      }
    }
  })
  let unrelated = Service::new("unrelated", req => {
    assert_eq(req.extensions().get("negotiated-seen"), Some("yes"))
    req.extensions().set("unrelated-seen", "yes")
    raise HttpError::NotFound("plain")
  })
  let req = representation_request("text/plain")
  @async.with_timeout(2000, async fn() {
    @async.with_task_group(group => {
      let first = group.spawn(() => waiting.call_or_error(req))
      failed.get()
      let other = unrelated.call_or_error(req).inner()
      assert_eq(other.status().code, 404)
      assert_eq(other.body().bytes_of(), b"plain")
      assert_eq(other.headers().get_all("Vary"), [])
      continue_call.put(())
      let varied = first.wait().inner()
      assert_eq(varied.status().code, 404)
      assert_eq(varied.body().bytes_of(), b"receipt unavailable")
      assert_eq(varied.headers().get_all("Vary"), ["Accept"])
    })
  })
  assert_eq(req.extensions().get("negotiated-seen"), Some("yes"))
  assert_eq(req.extensions().get("unrelated-seen"), Some("yes"))
}

///|
async test "nested service error mapping does not clear the waiting parent annotation" {
  let handler = representations([
    ("text/plain", _ => raise HttpError::NotFound("receipt unavailable")),
  ])
  let nested = Service::new("nested", _ => {
    raise HttpError::BadRequest("different")
  })
  let outer = Service::new("outer", req => {
    let attempted = Ok(handler(req)) catch { err => Err(err) }
    match attempted {
      Ok(response) => response
      Err(err) => {
        let inner = nested.call_or_error(req).inner()
        assert_eq(inner.status().code, 400)
        assert_eq(inner.headers().get_all("Vary"), [])
        raise err
      }
    }
  })
  let response = outer
    .call_or_error(representation_request("text/plain"))
    .inner()
  assert_eq(response.status().code, 404)
  assert_eq(response.headers().get_all("Vary"), ["Accept"])
}
