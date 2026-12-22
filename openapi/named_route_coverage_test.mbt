///|
test "named coverage audits registered routes rather than route aliases" {
  let app = @web.App::new()
    .try_get("/catal%6Fg/{item}", _ => @web.Response::text("Item"))
    .name_route("read", @http.Get, "/catal%6Fg/{item}")
    .name_route("alias", @http.Get, "/catal%6Fg/{item}")
    .try_get("/openapi.json", _ => @web.Response::text("Document"))
    .try_get("/updates", _ => @web.Response::text("Updates"))
    .name_route("updates", @http.Get, "/updates")
    .try_route(@http.Options, "/manual", _ => @web.Response::no_content())
  let doc = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "alias",
        body: None,
        responses: [{ status: 200, description: "Item", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  let report = @openapi.audit_named_route_document(app, doc, excluded=[
    ("GET", "/openapi.json"),
  ])
  assert_eq(report.length(), 3)
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::Excluded(verb="GET", pattern="/openapi.json"),
    ),
  )
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::UnmatchedRoute(
        verb="GET",
        pattern="/updates",
      ),
    ),
  )
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::UnsupportedRoute(
        verb="OPTIONS",
        pattern="/manual",
      ),
    ),
  )
  let without_exclusion = @openapi.audit_named_route_document(app, doc)
  assert_true(
    without_exclusion.contains(
      @openapi.NamedRouteCoverage::UnmatchedRoute(
        verb="GET",
        pattern="/openapi.json",
      ),
    ),
  )
  let wrong_path : Json = {
    "paths": { "/renamed/{item}": { "get": { "operationId": "alias" } } },
  }
  let report = @openapi.audit_named_route_document(app, wrong_path)
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::UnmatchedOperation(
        verb="GET",
        path="/renamed/{item}",
        operation_id=Some("alias"),
      ),
    ),
  )
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::UnmatchedRoute(
        verb="GET",
        pattern="/catal%6Fg/{item}",
      ),
    ),
  )
}

///|
test "named coverage rejects conflicting and stale exclusions" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("Catalog"))
    .name_route("catalog", @http.Get, "/catalog")
  let doc = @openapi.named_contract_routes_document(
    app,
    [
      {
        name: "catalog",
        body: None,
        responses: [{ status: 200, description: "Catalog", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  assert_eq(@openapi.audit_named_route_document(app, doc), [])
  assert_eq(
    @openapi.audit_named_route_document(app, doc, excluded=[
      ("GET", "/absent"),
      ("GET", "/catalog"),
    ]),
    [
      @openapi.NamedRouteCoverage::InvalidExclusion(
        verb="GET",
        pattern="/absent",
      ),
      @openapi.NamedRouteCoverage::InvalidExclusion(
        verb="GET",
        pattern="/catalog",
      ),
    ],
  )
}

///|
test "one name does not cover duplicate registrations of the same identity" {
  let one = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("Catalog"))
    .name_route("catalog", @http.Get, "/catalog")
  let doc = @openapi.named_contract_routes_document(
    one,
    [
      {
        name: "catalog",
        body: None,
        responses: [{ status: 200, description: "Catalog", }],
      },
    ],
    title="Catalog",
    version="1",
  )
  let duplicate = one.try_get("/catalog", _ => @web.Response::text("Other"))
  let report = @openapi.audit_named_route_document(duplicate, doc)
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::AmbiguousRoute(
        verb="GET",
        pattern="/catalog",
      ),
    ),
  )
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::UnmatchedOperation(
        verb="GET",
        path="/catalog",
        operation_id=Some("catalog"),
      ),
    ),
  )
}

///|
test "coverage exclusions cannot hide duplicate registrations" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("Catalog"))
    .try_get("/catalog", _ => @web.Response::text("Other"))
  let report = @openapi.audit_named_route_document(app, { "paths": {} }, excluded=[
    ("GET", "/catalog"),
  ])
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::InvalidExclusion(
        verb="GET",
        pattern="/catalog",
      ),
    ),
  )
  assert_true(
    report.contains(
      @openapi.NamedRouteCoverage::AmbiguousRoute(
        verb="GET",
        pattern="/catalog",
      ),
    ),
  )
}
