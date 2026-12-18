///|
async test "adopted HTTP1 keeps a no-content sync response reusable" {
  let headers = @http.Headers::new()
  headers.add("Host", "calendar.example")
  let writes = []
  let mut reads = 0
  let (response, reusable) = https_client_h1_exchange(
    @http.Get,
    Url::parse("https://calendar.example/sync/status"),
    headers,
    bytes => writes.push(bytes),
    limit => {
      reads += 1
      guard reads == 1 else { fail("waited for content after a 204") }
      let head = b"HTTP/1.1 204 No Content\r\nCache-Control: no-store\r\n\r\n"
      assert_true(head.length() <= limit)
      Some(head)
    },
    0,
  )
  assert_eq(writes, [
    b"GET /sync/status HTTP/1.1\r\nHost: calendar.example\r\n\r\n",
  ])
  assert_eq(reads, 1)
  assert_eq(response.head.status, 204)
  assert_eq(response.head.headers.get("Cache-Control"), Some("no-store"))
  assert_eq(response.body, b"")
  assert_eq(response.unread, b"")
  assert_true(reusable)
}
