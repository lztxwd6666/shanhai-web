///|
async test "upload route preserves field and file across valid multipart splits" {
  let app = @web.App::new().try_post(
    "/upload",
    req => {
      let parts = req.multipart_stream()
      assert_eq(parts.length(), 2)
      assert_eq(parts[0].name, "title")
      assert_eq(parts[0].filename, None)
      assert_eq(parts[0].data, @utf8.encode("café"))
      assert_eq(parts[1].name, "file")
      assert_eq(parts[1].filename, Some("notes.txt"))
      assert_eq(parts[1].content_type, Some("text/plain"))
      assert_eq(parts[1].data, b"maps\r\n")
      @web.Response::text("accepted")
    },
    streaming=true,
    body_limit=256L,
  )
  // Evaluated independently by scripts/check_multipart_fixture.py.
  let body = @utf8.encode(
    "--Catalog\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\ncafé\r\n--Catalog\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes.txt\"\r\nContent-Type: text/plain\r\n\r\nmaps\r\n\r\n--Catalog--\r\n",
  )
  let request = @testkit.TestRequest::new(@http.Post, "/upload").with_header(
    "Content-Type", "multipart/form-data; boundary=Catalog",
  )
  for split in 0..<=body.length() {
    let response = request
      .with_body_chunks([body[:split].to_owned(), body[split:].to_owned()])
      .send(app)
    assert_eq(response.status(), 200)
    assert_eq(response.text(), "accepted")
  }
}
