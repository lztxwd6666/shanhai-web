///|
fn upload_receipt(parts : Array[@http.Part]) -> @web.Response raise {
  assert_eq(parts.length(), 2)
  assert_eq(parts[0].name, "title")
  assert_eq(parts[0].filename, None)
  assert_eq(parts[0].data, @utf8.encode("café"))
  assert_eq(parts[1].name, "file")
  assert_eq(parts[1].filename, Some("notes.txt"))
  assert_eq(parts[1].content_type, Some("text/plain"))
  assert_eq(parts[1].data, b"maps\r\n")
  @web.Response::text("accepted")
}

///|
async fn main {
  let args = @env.args()
  let expect_continue = args.length() == 2 && args[1] == "--expect-continue"
  let limits = @http.MultipartLimits::new(
    parts=2,
    part_bytes=16,
    total_bytes=256L,
  )
  let app = @web.App::new()
    .try_post(
      "/upload",
      req => upload_receipt(req.multipart_stream(limits~)),
      streaming=true,
      body_limit=256L,
    )
    .try_post(
      "/buffered",
      req => upload_receipt(req.multipart(limits~)),
      body_limit=256L,
    )
    .try_post(
      "/count-buffered",
      req => @web.Response::text(req.multipart(limits~).length().to_string()),
      body_limit=256L,
    )
    .try_post(
      "/count-streamed",
      req => {
        @web.Response::text(req.multipart_stream(limits~).length().to_string())
      },
      streaming=true,
      body_limit=256L,
    )
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = if expect_continue {
        @process.run(
          "node",
          ["server/multipart_interop/expect_continue.mjs", address],
          cancel_handler=@process.hard_cancel(),
        )
      } else {
        @process.run(
          "python3",
          [
            "-I", "-B", "scripts/check_multipart_fixture.py", "--loopback", address,
          ],
          cancel_handler=@process.hard_cancel(),
        )
      }
      assert_eq(result.exit_code, 0)
    })
  })
}
