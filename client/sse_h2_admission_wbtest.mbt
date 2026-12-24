///|
async test "SSE admission only excludes pristine zero-capacity normal shutdown at cutoff zero" {
  for (cutoff, code, retired) in [(0, 0, true), (1, 0, false), (0, 1, false)] {
    let session = muxf_session()
    session.peer = session.peer.apply([{ id: 3, value: 0, }])
    session.plain.write_bytesview(@http2.settings_ack_frame()[:])
    session.plain.write_bytesview(@http2.goaway_frame(cutoff, code)[:])
    assert_eq(session.sse_retired_before_first_request(), retired)
    assert_eq(session.next_stream, 1)
    assert_true(session.streams.is_empty())
    assert_true(session.lease.closed)
    assert_eq(session.read_owners, 0)
  }
}

///|
async test "SSE admission never classifies a previously allocated stream or another transport fault" {
  let used = muxf_session()
  used.peer = used.peer.apply([{ id: 3, value: 0, }])
  used.next_stream = 3
  let wire = @http2.goaway_frame(0, 0)
  used.plain.write_bytesview(wire[:])
  assert_false(used.sse_retired_before_first_request())
  assert_eq(used.plain.to_bytes(), wire)
  let failed = muxf_session()
  failed.peer = failed.peer.apply([{ id: 3, value: 0, }])
  failed.abort_session(MuxProtocol("read interrupted"))
  assert_false(failed.sse_retired_before_first_request())
  let propagated = try {
    failed.wait_slot()
    false
  } catch {
    MuxIssue(MuxProtocol("read interrupted")) => true
    err => raise err
  }
  assert_true(propagated)
}

///|
async test "SSE admission falls back to ordinary admission after stream-level priority" {
  let session = muxf_session()
  session.peer = session.peer.apply([{ id: 3, value: 0, }])
  let wire = @buffer.Buffer()
  @http2.encode_frame(wire, Priority, 0, 1, b"\x00\x00\x00\x00\x10"[:])
  let shutdown = @http2.goaway_frame(0, 0)
  session.plain.write_bytesview(wire.to_bytes()[:])
  session.plain.write_bytesview(shutdown[:])
  assert_false(session.sse_retired_before_first_request())
  assert_eq(session.plain.to_bytes(), shutdown)
  let refused = try {
    session.wait_slot()
    false
  } catch {
    MuxIssue(MuxGoaway(0)) => true
    err => raise err
  }
  assert_true(refused)
}
