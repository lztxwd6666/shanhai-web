///|
async fn main {
  let args = @env.args()
  guard args.length() == 2 &&
    @string.parse_int(args[1]) is port &&
    port > 0 &&
    port <= 65535 else {
    fail("expected one loopback port")
  }
  let client = @client.Client::new().timeout_ms(2000)
  let (reason, cursor) = client.consume_sse_once(
    "http://127.0.0.1:\{port}/finite",
    max_bytes=8192,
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
