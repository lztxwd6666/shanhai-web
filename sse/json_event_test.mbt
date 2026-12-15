///|
#derive(ToJson)
struct NoteUpdate {
  title : String
}

///|
async test "JSON event sends typed application data with existing metadata" {
  let payload : NoteUpdate = { title: "Notes: \"Café\"", }
  let event = Event::json(payload, kind="update", id="7", retry=2500)
  let sink = @web.BufferSink::new()
  assert_eq(Stream::new(sink).try_send(event), Sent)
  assert_eq(
    @utf8.decode_lossy(sink.bytes()),
    "id: 7\nevent: update\nretry: 2500\ndata: {\"title\":\"Notes: \\\"Café\\\"\"}\n\n",
  )
  assert_eq(event.data, "{\"title\":\"Notes: \\\"Café\\\"\"}")
}

///|
test "JSON null is application data rather than a silent control block" {
  let absent : String? = None
  let event = Event::json(absent, comment="snapshot")
  assert_eq(event.encode(), ": snapshot\ndata: null\n\n")
}
