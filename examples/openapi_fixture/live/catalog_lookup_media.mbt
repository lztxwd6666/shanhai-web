///|
let catalog_actor_header = "X-Catalog-Actor"

///|
fn catalog_lookup_representation(
  req : @web.Request,
  item : Json,
  contract : @validation.JsonObjectContract,
) -> @web.Response {
  let json = catalog_reply(item, contract, 200)
  if json.inner().status().code != 200 {
    return json
  }
  let response = match
    req.negotiate_media_type(["application/json", "text/plain"]) {
    Some("application/json") => json
    Some("text/plain") => {
      guard @validation.json_at(["title"], item) is Some(@json.String(title)) else {
        return @web.Response::text(
          "Catalog response did not match its contract",
        ).status(500)
      }
      @web.Response::text(title)
    }
    _ => @web.Response::text("not acceptable").status(406)
  }
  response.vary("Accept")
}
