///|
struct SecretExtractor {}

///|
pub impl Extractor for SecretExtractor with fn extract(_req) {
  raise Failure("postgres://user:pw@host")
}

///|
async test "a custom extractor failure becomes a safe 500 with log-only detail" {
  ignore(SecretExtractor::{ })
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let svc = Service::new("extract", r => {
    let _value : SecretExtractor = extract(r)
    Response::text("ok")
  })
  let response = svc.call_or_error(req)
  assert_eq(response.inner().status().code, 500)
  assert_eq(response.inner().body().bytes_of(), b"internal server error")
  let body = @utf8.decode_lossy(response.inner().body().bytes_of())
  assert_false(body.contains("postgres://"))
  let detail = req.extensions().get(ERROR_DETAIL_KEY).unwrap_or("")
  assert_true(detail.contains("postgres://user:pw@host"), msg=detail)
}
