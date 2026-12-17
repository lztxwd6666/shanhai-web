///|
test "mixed response fields cannot add operations or statuses or overwrite content" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("catalog"))
    .name_route("read", @http.Get, "/catalog")
  let fields : Array[@validation.JsonField] = [
    { name: "title", kind: String, required: true, },
  ]
  for
    (name, status, expected) in [
      ("missing", 200, "operation"),
      ("read", 404, "status"),
      ("read", 200, "content"),
      ("read", 204, "bodyless"),
    ] {
    let actual = try
      @openapi.named_mixed_operation_document(
        app,
        [
          GetWithMetadata(name="read", query=[], responses=[
            {
              response: { status: 200, description: "Catalog", },
              fields: Some(fields),
            },
            { response: { status: 204, description: "Empty", }, fields: None, },
          ]),
        ],
        [],
        [],
        response_fields=Map([(name, Map([(status, fields)]))]),
        title="Catalog",
        version="1",
      )
    catch {
      @openapi.NamedMixedResponseError::UnknownResponseOperation(_) =>
        "operation"
      @openapi.NamedMixedResponseError::UnknownResponseStatus(..) => "status"
      @openapi.NamedMixedResponseError::ResponseContentAlreadyDeclared(..) =>
        "content"
      @openapi.NamedJsonResponseError::NoContentStatus(_) => "bodyless"
      error => raise error
    } noraise {
      _ => "accepted"
    }
    assert_eq(actual, expected)
  }
}
