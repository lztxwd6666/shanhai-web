///|
test "trailer declaration snapshots names and completion preserves declaration order" {
  let names = ["X-Report-Rows", "x-report-parts"]
  let mut completions = 0
  let response = Response::stream_with_trailers(
    async fn(sink) { sink.end() },
    names~,
    complete=() => {
      completions += 1
      [("X-Report-Parts", "2"), ("x-report-rows", "7")]
    },
  ).header("X-Report-Rows", "not final")
  names[0] = "x-other"
  guard response.trailers() is Some(trailers) else {
    fail("missing declaration")
  }
  let head = trailers.initial_response(response, announce=true).inner()
  assert_eq(
    head.headers().get("trailer"),
    Some("x-report-rows, x-report-parts"),
  )
  assert_eq(head.headers().get("x-report-rows"), None)
  assert_eq(completions, 0)
  assert_eq(trailers.finish(), [("x-report-rows", "7"), ("x-report-parts", "2")])
  assert_eq(completions, 1)
}
