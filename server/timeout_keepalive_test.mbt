///|
async test "timeout layer returns 504 and reuses the keep-alive connection" {
  let layer = match @middleware.timeout(20) {
    Some(layer) => layer
    None => fail("timeout config")
  }
  let slow_entered = [false]
  let ok_calls = [0]
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/slow", _ => {
      slow_entered[0] = true
      @async.sleep(200)
      @web.Response::text("late")
    })
    .try_get("/ok", _ => {
      ok_calls[0] = ok_calls[0] + 1
      @web.Response::text("ok")
    })
  let input = b"GET /slow HTTP/1.1\r\nHost: a\r\n\r\nGET /ok HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n"
  let scripted = ScriptedTransport::new(input)
  let transport : &Transport = scripted
  let conn = Connection::new(transport)
  @async.with_timeout(3_000, async fn() {
    serve_connection(app, conn, Config::new()) catch {
      _ => ()
    }
  }) catch {
    _ => fail("timeout keep-alive exchange hung")
  }
  let out = @utf8.decode_lossy(scripted.written())
  assert_true(slow_entered[0])
  assert_true(out.contains("504"), msg=out)
  assert_true(out.contains("request timed out"), msg=out)
  assert_true(out.contains("200 OK"), msg=out)
  let pieces = out.split("request timed out").collect()
  assert_eq(pieces.length(), 2)
  assert_true(pieces[1].contains("200 OK"), msg=pieces[1])
  assert_eq(ok_calls[0], 1)
}
