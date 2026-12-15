///|
/// A streaming route hands the handler a `Payload`, not a buffered body.
/// Calling `body()` there used to return an empty slice silently, so a handler
/// that forgot `body_stream()` read every upload as zero bytes with no error.
/// It must raise instead.
async test "body() raises on a streaming route instead of returning empty" {
  let chunks = @ref.Ref([b"payload"])
  let payload = Payload::new(read=fn(_max) {
    match chunks.val {
      [x] => {
        chunks.val = []
        Some(x)
      }
      _ => None
    }
  })
  let inner = @http.Request::new(
    verb=Post,
    target="/upload",
    version=Http11,
    headers=@http.Headers::new(),
    body=b"",
  )
  let req = Request::new(inner, []).with_payload(payload)
  let outcome = Result::Ok(req.body()) catch { e => Err(e) }
  match outcome {
    Ok(_) => fail("body() should have raised on a streaming route")
    Err(HttpError::BadRequest(msg)) =>
      assert_true(
        msg.contains("body_stream"),
        msg="the error should point at body_stream()",
      )
    Err(_) => fail("unexpected error variant")
  }
}

///|
/// A buffered route still reads normally: the guard is only for streaming.
async test "body() still returns the buffered body" {
  let inner = @http.Request::new(
    verb=Post,
    target="/echo",
    version=Http11,
    headers=@http.Headers::new(),
    body=b"hello",
  )
  let req = Request::new(inner, [])
  assert_eq(req.body(), b"hello")
}

///|
/// A read just beyond an unknown-length body at its cap proves EOF. Further
/// reads must not call back into the transport.
async test "an exact-limit probe marks a payload exhausted" {
  let calls = @ref.Ref(0)
  let payload = Payload::new(
    read=fn(_) {
      calls.val = calls.val + 1
      if calls.val == 1 {
        Some(b"abc")
      } else {
        None
      }
    },
    limit=Some(3L),
  )
  assert_eq(payload.read_all(limit=3L), b"abc")
  assert_true(payload.is_exhausted())
  assert_eq(payload.read(), None)
  assert_eq(calls.val, 2)
}
