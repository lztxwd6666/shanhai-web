///|
async fn compress_with_cache_control(fields : Array[String]) -> @web.Response {
  let app = @web.App::new()
    .wrap(compress())
    .get("/", _ => {
      let mut response = @web.Response::text(big_text())
      for value in fields {
        response = response.header("Cache-Control", value)
      }
      response
    })
  app.handle(comp_req([("Accept-Encoding", "gzip")]))
}

///|
async test "quoted Cache-Control arguments do not suppress gzip" {
  let note =
    #|cache-note="draft \"v2, no-transform, preview\"", max-age=60
  let response = compress_with_cache_control([note])
  let headers = response.inner().headers()
  assert_eq(headers.get("Content-Encoding"), Some("gzip"))
  assert_eq(headers.get_all("Cache-Control"), [note])
  assert_eq(
    @gzip.decompress(response.inner().body().bytes_of()),
    @utf8.encode(big_text()),
  )
}

///|
async test "a standalone no-transform still suppresses gzip after a quoted argument" {
  let note =
    #|cache-note="draft \"v2\", preview"
  for
    fields in [
      [note, "max-age=60, No-Transform"],
      [note + ", max-age=60, No-Transform"],
    ] {
    let response = compress_with_cache_control(fields)
    let headers = response.inner().headers()
    assert_eq(headers.get("Content-Encoding"), None)
    assert_eq(headers.get_all("Cache-Control"), fields)
    assert_eq(response.inner().body().bytes_of(), @utf8.encode(big_text()))
  }
}
