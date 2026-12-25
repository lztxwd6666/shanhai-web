///|
async fn main {
  let args = @env.args()
  let terminal = args.length() == 4 && args[1] == "--tls-terminal-ca"
  let cursor_limit = args.length() == 4 &&
    args[1] == "--tls-checkpoint-limit-ca"
  let batches = terminal ||
    cursor_limit ||
    (args.length() == 4 && args[1] == "--tls-batches-ca")
  let hints = args.length() >= 4 && args[1] == "--tls-subscribe-hints-ca"
  let plain_subscribe = args.length() >= 3 && args[1] == "--subscribe"
  let subscribe = plain_subscribe ||
    hints ||
    (args.length() >= 4 && args[1] == "--tls-subscribe-ca")
  let tls = !plain_subscribe &&
    args.length() >= 4 &&
    (args[1] == "--tls-ca" || batches || subscribe)
  let port_index = if tls { 3 } else if plain_subscribe { 2 } else { 1 }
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
  if subscribe {
    let result = client.subscribe_sse(
      origin + "/finite",
      max_bytes=8192,
      max_responses=6,
      total_timeout_ms=5000,
      reconnect_delay_ms=25,
      max_reconnect_delay_ms?=if hints { Some(220) } else { None },
      last_event_id?,
      on_event=event => {
        println(event.id + ": " + event.data)
        true
      },
    )
    println("responses: " + result.responses.to_string())
    println("cursor: " + result.cursor.unwrap_or("(none)"))
    match result.reason {
      @client.NoProgress => println("server stopped")
      @client.ResponseLimit => println("response limit")
      @client.ByteLimit => println("byte limit")
      _ => fail("unexpected subscription end")
    }
    return
  }
  if batches {
    let result = client.consume_sse_batches(
      origin + "/finite",
      max_bytes=if cursor_limit { 16384 } else { 8192 },
      max_responses=3,
      total_timeout_ms=5000,
      bearer_token?=@env.get_env_var("SHANHAI_SSE_BEARER"),
      on_event=event => {
        println(event.data)
        true
      },
      confirm_checkpoint=id => {
        println("checkpoint: " + id)
        if id == "next" {
          @client.ConfirmAndContinue
        } else {
          @client.ConfirmAndStop
        }
      },
    )
    assert_eq(result.responses, 2)
    guard result.cursor is Some(id) else { fail("expected a confirmed cursor") }
    if terminal || cursor_limit {
      assert_true(result.reason is @client.NoProgress)
      assert_eq(id, "next")
      println("no progress: " + id)
    } else {
      assert_true(result.reason is @client.ConfirmedStop)
      println("confirmed stop: " + id)
    }
    return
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
