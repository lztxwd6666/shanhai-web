///|
let peer : String =
  #|import gzip
  #|import http.client
  #|import sys
  #|
  #|client = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|try:
  #|    for preference, encoding, locale, expected in (
  #|        ("en", "identity", "en", "Available\n"),
  #|        ("en;q=0.4, zh-CN;q=0.9", "gzip", "zh", "有货\n"),
  #|    ):
  #|        client.request("GET", "/stock", headers={
  #|            "Accept-Language": preference,
  #|            "Accept-Encoding": encoding,
  #|        })
  #|        with client.getresponse() as response:
  #|            assert response.status == 200
  #|            assert response.headers.get_all("Content-Language") == [locale]
  #|            vary = [name.strip().lower() for field in response.headers.get_all("Vary", [])
  #|                    for name in field.split(",")]
  #|            assert sorted(vary) == ["accept-encoding", "accept-language"], vary
  #|            raw = response.read(4097)
  #|            assert len(raw) <= 4096
  #|            if encoding == "gzip":
  #|                assert response.headers.get_all("Content-Encoding") == ["gzip"]
  #|                raw = gzip.decompress(raw)
  #|            else:
  #|                assert response.getheader("Content-Encoding") is None
  #|            assert raw == (expected * 128).encode("utf-8")
  #|finally:
  #|    client.close()
  #|print("verified both locale and compression cache keys with exact identity and gzip representations")

///|
async fn main {
  let catalog = @i18n.Catalog::new(default="en", locales=[
    ("en", [("available", "Available\n")]),
    ("zh", [("available", "有货\n")]),
  ])
  let app = @web.App::new()
    .try_get("/stock", req => {
      let message = catalog
        .message(catalog.locale_of(req), "available")
        .unwrap_or("")
      @web.Response::text(message.repeat(128))
    })
    .wrap(@i18n.layer(catalog))
    .wrap(@middleware.compress())
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let result = @process.run(
        "python3",
        ["-I", "-B", "-c", peer, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(result.exit_code, 0)
    })
  })
}
