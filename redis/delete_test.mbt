///|
async test "deleting an empty key selection sends no command" {
  with_listener(async fn(server, port) {
    @async.with_task_group(group => {
      let result = group.spawn(async fn() {
        let conn = Conn::connect(port~)
        defer conn.close()
        let selected : Array[String] = ["article:keep"].filter(_ => false)
        let empty = del(conn, selected)
        let removed = del(conn, ["article:old", "article:missing"])
        (empty, removed)
      })
      let peer = server.accept()
      defer peer.close()
      // Only the nonempty deletion should reach the connection.
      assert_eq(peer.read_exactly(4), b"*3\r\n")
      let request = b"$3\r\nDEL\r\n$11\r\narticle:old\r\n$15\r\narticle:missing\r\n"
      assert_eq(peer.read_exactly(request.length()), request)
      peer.write(b":1\r\n")
      assert_eq(result.wait(), (0L, 1L))
    })
  })
}
