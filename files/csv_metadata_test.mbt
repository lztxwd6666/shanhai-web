///|
async test "a static CSV download reports its registered type for GET and HEAD" {
  let root = @fs.tmpdir(prefix="shanhai-csv-")
  defer @fs.remove(root, recursive=true)
  let bytes = b"item,count\r\nbooks,2\r\n"
  @fs.write_binary(root + "/Inventory.CSV", bytes)
  let handler = files(FilesConfig::new(root))
  for verb in [@http.Get, @http.Head] {
    let request = @web.Request::new(
      @http.Request::new(
        verb~,
        target="/Inventory.CSV",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let response = handler(request).inner()
    assert_eq(response.status().code, 200)
    assert_eq(response.headers().get("content-type"), Some("text/csv"))
    assert_eq(
      response.wire_body(verb),
      if verb is @http.Head {
        b""
      } else {
        bytes
      },
    )
  }
}
