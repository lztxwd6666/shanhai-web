///|
async test "mux connection control: the first server frame must supply peer settings" {
  for first in [@http2.settings_ack_frame(), @http2.ping_ack_frame(b"preface!")] {
    let session = muxf_session()
    session.plain.write_bytesview(first[:])
    let protocol_error = try {
      session.receive_server_preface()
      false
    } catch {
      MuxIssue(MuxProtocol(_)) => true
      _ => false
    }
    assert_true(protocol_error)
    assert_true(session.closed)
  }
}
