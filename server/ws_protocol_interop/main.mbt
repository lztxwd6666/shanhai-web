///|
let peer : String =
  #|import asyncio
  #|import sys
  #|from websockets.asyncio.client import connect
  #|
  #|async def main():
  #|    async with connect(
  #|        "ws://" + sys.argv[1] + "/catalog", subprotocols=["catalog.v2", "catalog.v1"],
  #|        compression=None, proxy=None, open_timeout=2, close_timeout=2,
  #|    ) as client:
  #|        assert client.subprotocol == "catalog.v1"
  #|        assert client.response.headers.get_all("Sec-WebSocket-Protocol") == ["catalog.v1"]
  #|        await client.send("stock books")
  #|        assert await client.recv() == "catalog.v1: 2 books"
  #|        await client.close(code=1000)
  #|        assert client.close_code == 1000
  #|
  #|asyncio.run(main())
  #|print("verified server-selected catalog.v1, exact stock exchange and normal close")

///|
async fn main {
  let app = @web.App::new().try_get("/catalog", req => {
    let key = @ws.validate(req) catch {
      _ => return @web.Response::text("upgrade required").status(400)
    }
    @ws.accept_with_protocols(req, key, supported=["catalog.v1"], async fn(
      conn,
      selected,
    ) {
      assert_eq(selected, Some("catalog.v1"))
      if conn.recv() is Some(message) {
        assert_eq(message.text(), Some("stock books"))
        conn.send_text("catalog.v1: 2 books")
        ignore(conn.recv())
      }
    })
  })
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(7000, () => {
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
