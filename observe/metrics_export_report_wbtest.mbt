///|
test "OTLP metrics reporting accepts empty and default acknowledgments" {
  for
    (status, body) in [
      (200, b""),
      (204, b""),
      (200, b"{}"),
      (200, b"{\"partialSuccess\":{}}"),
      (200, b"{\"partialSuccess\":{},\"futureField\":true}"),
      (
        200, b"{\"partialSuccess\":{\"rejectedDataPoints\":\"0\",\"errorMessage\":\"\"}}",
      ),
    ] {
    assert_true(classify_metrics_acknowledgment(status, body) is Accepted)
  }
}

///|
test "OTLP metrics reporting preserves rejected counts and warning-only details" {
  let rejected = b"{\"partialSuccess\":{\"rejectedDataPoints\":\"9223372036854775807\",\"errorMessage\":\"choice of labels\"}}"
  match classify_metrics_acknowledgment(200, rejected) {
    PartialSuccess(rejected_data_points~, warning~) => {
      assert_eq(rejected_data_points, 9223372036854775807L)
      assert_eq(warning, Some("choice of labels"))
    }
    _ => fail("missing reported rejection")
  }
  let warned = b"{\"partialSuccess\":{\"errorMessage\":\"choice of labels\"}}"
  match classify_metrics_acknowledgment(200, warned) {
    PartialSuccess(rejected_data_points~, warning~) => {
      assert_eq(rejected_data_points, 0L)
      assert_eq(warning, Some("choice of labels"))
    }
    _ => fail("missing reported warning")
  }
  let unquoted = b"{\"partialSuccess\":{\"rejectedDataPoints\":9007199254740993}}"
  match classify_metrics_acknowledgment(200, unquoted) {
    PartialSuccess(rejected_data_points~, warning~) => {
      assert_eq(rejected_data_points, 9007199254740993L)
      assert_eq(warning, None)
    }
    _ => fail("missing unquoted integer")
  }
}

///|
test "OTLP metrics reporting does not imply acceptance for unrecognized responses" {
  for
    (status, body) in [
      (202, b""),
      (204, b"{}"),
      (200, b"{"),
      (200, b"[]"),
      (200, b"{\"result\":\"ok\"}"),
      (200, b"{\"partialSuccess\":null}"),
      (200, b"{\"partialSuccess\":{\"rejectedSpans\":1}}"),
      (200, b"{\"partialSuccess\":{\"rejectedDataPoints\":\"-1\"}}"),
      (
        200, b"{\"partialSuccess\":{\"rejectedDataPoints\":\"9223372036854775808\"}}",
      ),
      (200, b"{\"partialSuccess\":{\"rejectedDataPoints\":1.5}}"),
      (200, b"{\"partialSuccess\":{\"rejectedDataPoints\":1e3}}"),
      (200, b"{\"partialSuccess\":{\"futureField\":true}}"),
      (200, b"{\"partialSuccess\":{\"errorMessage\":9}}"),
    ] {
    assert_true(
      classify_metrics_acknowledgment(status, body)
      is UnrecognizedAcknowledgment,
    )
  }
}
