///|
async fn main {
  let contract = @validation.JsonObjectContract::new([
    { name: "title", kind: String, required: true, },
  ])
  let app = @web.App::new()
    .try_post("/catalog", req => catalog_write(req, contract, 201))
    .try_get("/catalog/{item}", req => {
      @web.Response::json({ "item": req.param("item").unwrap_or("") })
    })
    .try_patch("/catalog/{item}", req => catalog_write(req, contract, 200))
    .name_route("create", @http.Post, "/catalog")
    .name_route("lookup", @http.Get, "/catalog/{item}")
    .name_route("update", @http.Patch, "/catalog/{item}")
  let args = @env.args()
  if args.length() == 2 && args[1] == "serve" {
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config=@server.Config::new(port=config.port))
  } else {
    let write_statuses : (Int32, String) -> Array[@openapi.ResponseDescription] = (
      code : Int32,
      description : String,
    ) => {
      [
        { status: code, description, },
        { status: 422, description: "Validation failed", },
      ]
    }
    let document = @openapi.named_contract_routes_document(
      app,
      [
        {
          name: "create",
          body: Some((contract, true)),
          responses: write_statuses(201, "Created"),
        },
        {
          name: "lookup",
          body: None,
          responses: [{ status: 200, description: "Lookup", }],
        },
        {
          name: "update",
          body: Some((contract, true)),
          responses: write_statuses(200, "Updated"),
        },
      ],
      title="Live catalog",
      version="1",
    )
    println(document.stringify())
  }
}

///|
fn catalog_write(
  req : @web.Request,
  contract : @validation.JsonObjectContract,
  status : Int32,
) -> @web.Response raise {
  let body : Json = req.json()
  let issues = contract.validate(body)
  if issues.is_empty() {
    @web.Response::json(body).status(status)
  } else {
    @web.Response::json(@validation.errors_to_json(issues)).status(422)
  }
}
