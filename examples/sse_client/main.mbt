///|
async fn main {
  let args = @env.args()
  let tls = args.length() >= 4 && args[1] == "--tls-ca"
  let port_index = if tls { 3 } else { 1 }
  guard (args.length() == port_index + 1 || args.length() == port_index + 2) &&
    @string.parse_int(args[port_index]) is port &&
    port > 0 &&
    port <= 65535 else {
    fail("expected a loopback port and an optional resume cursor")
  }
  let last_event_id = if args.length() == port_index + 2 {
    Some(args[port_index + 1])
  } else {
    None
  }
  let client = @client.Client::new().timeout_ms(2000)
  let client = if tls { client.tls_root(args[2]) } else { client }
  defer client.close()
  let origin = if tls {
    "https://localhost:\{port}"
  } else {
    "http://127.0.0.1:\{port}"
  }
  let (reason, cursor) = client.consume_sse(
    origin + "/finite",
    max_bytes=8192,
    last_event_id?,
    bearer_token?=@env.get_env_var("SHANHAI_SSE_BEARER"),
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
