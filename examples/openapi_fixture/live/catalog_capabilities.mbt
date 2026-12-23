///|
let catalog_allow = "GET, HEAD, POST, OPTIONS"

///|
let catalog_accept_post = "application/json"

///|
fn catalog_capabilities() -> @web.Response {
  @web.Response::no_content()
  .header("Allow", catalog_allow)
  .header("Accept-Post", catalog_accept_post)
}

///|
fn catalog_capabilities_contract() -> @openapi.NamedRouteContract {
  {
    name: "catalogCapabilities",
    body: None,
    responses: [{ status: 204, description: "Catalog capabilities", }],
  }
}

///|
fn catalog_capabilities_headers() -> Map[String, Json] {
  Map([
    ("Allow", { "schema": { "type": "string", "enum": [catalog_allow] } }),
    (
      "Accept-Post",
      { "schema": { "type": "string", "enum": [catalog_accept_post] } },
    ),
  ])
}
