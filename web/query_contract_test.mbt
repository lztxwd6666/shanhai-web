///|
test "request query validation keeps scalar and repeated strings" {
  let contract = @validation.JsonObjectContract::new(
    [
      { name: "mode", kind: String, required: false, },
      { name: "title", kind: Array, required: true, },
    ],
    rules=Map([
      (
        "title",
        @validation.JsonFieldRule::Array(
          @validation.JsonArrayRule::new(
            min=1,
            max=3,
            items=@validation.JsonFieldRule::Kind(String),
          ),
        ),
      ),
    ]),
  ).closed()
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/reports?mode=preview&title=Caf%C3%A9&title=Tea+Time",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let expected : @json.Json = {
    "mode": "preview",
    "title": ["Café", "Tea Time"],
  }
  assert_eq(req.validate_query(contract), expected)
}
