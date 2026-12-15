///|
/// Exercise the connection driver: a TestRequest goes straight to the app
/// and would not check the route's upload budget.
async fn put_over_http(app : @web.App, length : Bytes, body : Bytes) -> Bytes {
  let wire = b"PUT /files/cap.bin HTTP/1.1\r\nHost: localhost\r\nContent-Length: " +
    length +
    b"\r\nConnection: close\r\n\r\n" +
    body
  let transport = @server.ScriptedTransport::new(wire)
  @server.serve_connection(
    app,
    @server.Connection::new(transport),
    @server.Config::new(),
  )
  transport.written()
}

///|
async test "storage accepts exactly 8 MiB and rejects one more byte without overwriting" {
  let workdir = @fs.tmpdir(prefix="shanhai-storage-limit-")
  defer @fs.remove(workdir, recursive=true)
  let app = routes(prepare_local_store(workdir))
  let exact = Bytes::make(8 * 1024 * 1024, b'A')
  let accepted = put_over_http(app, b"8388608", exact)
  assert_true(
    accepted.has_prefix(b"HTTP/1.1 204 "),
    msg="an 8 MiB request should reach the storage handler",
  )
  let oversized = Bytes::make(8 * 1024 * 1024 + 1, b'B')
  let rejected = put_over_http(app, b"8388609", oversized)
  assert_true(rejected.has_prefix(b"HTTP/1.1 413 "))
  assert_true(@fs.read_binary(workdir + "/cap.bin") == exact)
}
