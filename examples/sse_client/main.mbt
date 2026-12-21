///|
async fn main {
  let args = @env.args()
  guard (args.length() == 2 || args.length() == 3) &&
    @string.parse_int(args[1]) is port &&
    port > 0 &&
    port <= 65535 else {
    fail("expected a loopback port and an optional resume cursor")
  }
  let last_event_id = if args.length() == 3 { Some(args[2]) } else { None }
  let client = @client.Client::new().timeout_ms(2000)
  defer client.close()
  let (reason, cursor) = client.consume_sse_once(
    "http://127.0.0.1:\{port}/finite",
    max_bytes=8192,
    last_event_id?,
    on_event=event => {
      println(event.data)
      true
    },
  )
  assert_true(reason is @sse.EndOfInput)
  if cursor is Some(id) {
    println("cursor: " + id)
  }
}
