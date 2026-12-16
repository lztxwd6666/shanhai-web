///|
fn short_or_complete_payload(remaining : Int64?, limit : Int64?) -> Payload {
  let available : @ref.Ref[Bytes?] = @ref.Ref(Some(b"abc"))
  Payload::new(
    read=fn(_max_len) {
      let returned = available.val
      available.val = None
      returned
    },
    remaining~,
    limit~,
  )
}

///|
async test "a known-length custom reader cannot report early EOF as success" {
  // The second case reaches the payload cap before the underlying EOF probe.
  for limit in [None, Some(3L)] {
    let payload = short_or_complete_payload(Some(6L), limit)
    let refused = try payload.read_all(limit=6L) catch {
      @http.BodyError::BadLength(message) => message == "unexpected EOF in body"
      err => raise err
    } noraise {
      _ => false
    }
    assert_true(refused)
    assert_false(payload.is_exhausted())
  }
}

///|
async test "exact and unknown-length custom readers still end cleanly" {
  for remaining in [Some(3L), None] {
    let payload = short_or_complete_payload(remaining, Some(3L))
    assert_eq(payload.read_all(limit=6L), b"abc")
    assert_true(payload.is_exhausted())
  }
}
