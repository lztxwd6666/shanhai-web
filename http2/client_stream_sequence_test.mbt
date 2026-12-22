///|
test "client stream sequences informational and final heads before DATA" {
  let state = ClientResponseSequence::new(1, @http.Get)
  guard parse_client_response_head([Field::{ name: ":status", value: "103", }])
    is Some(hint) else {
    fail("expected informational head")
  }
  let interim = state.receive_head(hint, end_stream=false)
  assert_false(interim.is_complete())
  guard parse_client_response_head([Field::{ name: ":status", value: "200", }])
    is Some(head) else {
    fail("expected final head")
  }
  let opened = interim.receive_head(head, end_stream=false)
  let first = decode_client_response_data({
    header: { length: 4, kind: Data, flags: 0, stream_id: 1, },
    payload: b"book",
  })
  let partial = opened.receive_data(first)
  assert_false(partial.is_complete())
  let last = decode_client_response_data({
    header: { length: 1, kind: Data, flags: flag_end_stream(), stream_id: 1, },
    payload: b"s",
  })
  assert_true(partial.receive_data(last).is_complete())
  assert_false(opened.is_complete())
}

///|
test "client HEAD response can complete on its final head" {
  let state = ClientResponseSequence::new(3, @http.Head)
  guard parse_client_response_head([
      Field::{ name: ":status", value: "200", },
      { name: "content-length", value: "42", },
    ])
    is Some(head) else {
    fail("expected final head")
  }
  assert_true(state.receive_head(head, end_stream=true).is_complete())
}

///|
test "client PUT and PATCH response sequences allow a completed representation" {
  for verb in [@http.Put, @http.Patch] {
    let state = ClientResponseSequence::new(1, verb)
    guard parse_client_response_head([Field::{ name: ":status", value: "200", }])
      is Some(head) else {
      fail("expected final head")
    }
    let opened = state.receive_head(head, end_stream=false)
    let data = decode_client_response_data({
      header: { length: 7, kind: Data, flags: flag_end_stream(), stream_id: 1, },
      payload: b"updated",
    })
    assert_true(opened.receive_data(data).is_complete())
  }
}
