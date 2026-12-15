///|
let signup_request : @testkit.TestRequest = @testkit.TestRequest::new(
  @http.Post,
  "/signup",
)

///|
async fn signup(
  request : @testkit.TestRequest,
  locale? : String,
) -> @testkit.TestResponse {
  let app = @web.App::new().try_post("/signup", req => {
    let body : Map[String, @json.Json] = req.json()
    match locale {
      Some(locale) => @doc_snippets.localized_signup(body, locale)
      None => @doc_snippets.validated_signup(body)
    }
  })
  request.send(app)
}

///|
async test "signup accepts ten Unicode code points" {
  let response = signup(
    signup_request.with_json({ "age": 20, "name": "123456789🌊" }),
  )
  assert_eq(response.status(), 204)
  assert_eq(response.body(), b"")
}

///|
async test "signup counts Unicode code points and reports failures in rule order" {
  let at_limit = signup(signup_request.with_json({ "name": "123456789🌊" }))
  assert_eq(at_limit.status(), 422)
  assert_eq(at_limit.json(), {
    "schema_version": 1,
    "errors": [{ "path": "/age", "code": "missing", "args": {} }],
  })
  let over = signup(signup_request.with_json({ "name": "1234567890🌊" }))
  assert_eq(over.status(), 422)
  assert_eq(over.json(), {
    "schema_version": 1,
    "errors": [
      { "path": "/age", "code": "missing", "args": {} },
      { "path": "/name", "code": "length", "args": { "max": 10 } },
    ],
  })
}

///|
async test "signup rejects malformed JSON or the wrong shape before validation" {
  for body in [b"{", b"[]"] {
    let response = signup(signup_request.with_body(body))
    assert_eq(response.status(), 400)
  }
}

///|
async test "localized signup preserves the envelope and translates only the length error" {
  let request = signup_request.with_json({ "name": "1234567890🌊" })
  let translated = signup(request, locale="zh-Hans-CN")
  assert_eq(translated.status(), 422)
  assert_eq(translated.json(), {
    "schema_version": 1,
    "errors": [
      { "path": "/age", "code": "missing", "args": {} },
      {
        "path": "/name",
        "code": "length",
        "args": { "max": 10 },
        "message": "长度超出上限",
      },
    ],
  })
  let neutral = signup(request)
  let untranslated = signup(request, locale="fr-CA")
  assert_eq(untranslated.status(), 422)
  assert_eq(untranslated.body(), neutral.body())
}
