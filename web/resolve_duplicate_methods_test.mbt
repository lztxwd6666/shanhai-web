///|
struct CatalogEditionCheck {
  examined : @ref.Ref[Int32]
}

///|
impl Guard for CatalogEditionCheck with fn check(self, req) {
  self.examined.val += 1
  req.query_or("edition", "standard") == "preview"
}

///|
fn assert_one_catalog_edition_check(
  pattern : String,
  path : String,
) -> Unit raise {
  let examined = @ref.Ref(0)
  let check : &Guard = CatalogEditionCheck::{ examined, }
  let app = App::new().try_get(
    pattern,
    _ => Response::text("preview catalog"),
    guards=[check],
  )
  let req = Request::new(
    @http.Request::new(
      verb=@http.Get,
      target=path + "?edition=standard",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  // Route planners may combine the requested method with configured
  // alternatives; the configured GET is not a second request to the route.
  let resolved = app.resolve_verbs(req, [req.verb(), @http.Head, @http.Get])
  assert_true(resolved is Resolved::NotFound)
  assert_eq(examined.val, 1)
}

///|
test "a repeated acceptable verb does not recheck a static catalog" {
  assert_one_catalog_edition_check("/catalog", "/catalog")
}

///|
test "a repeated acceptable verb does not recheck a dynamic catalog" {
  assert_one_catalog_edition_check("/catalog/{shelf}", "/catalog/fiction")
}
