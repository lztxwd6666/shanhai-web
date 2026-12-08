///|
/// SSE field framing. The format treats CRLF, LF, and CR all as line ends, and
/// an event/id field must never carry a raw newline (it would inject a field).

///|
test "data with a bare CR is split into data lines" {
  let e = Event::new(data="a\rb")
  let text = e.encode()
  // No raw CR survives inside a `data:` line.
  assert_false(text.contains("a\rb"), msg=text)
  assert_true(text.contains("data: a\n"), msg=text)
  assert_true(text.contains("data: b\n"), msg=text)
}

///|
test "data with CRLF is split without leaving a carriage return" {
  let e = Event::new(data="a\r\nb")
  let text = e.encode()
  assert_false(text.contains("\r"), msg=text)
  assert_true(text.contains("data: a\n"), msg=text)
  assert_true(text.contains("data: b\n"), msg=text)
}

///|
test "an event name cannot inject a new field" {
  let e = Event::new(data="x", kind="a\nid: 1")
  let text = e.encode()
  // The injected `id:` must not become a line of its own.
  assert_false(text.contains("\nid: 1"), msg=text)
}

///|
test "an id cannot inject a new field" {
  let e = Event::new(data="x", id="1\ndata: y")
  let text = e.encode()
  assert_false(text.contains("\ndata: y"), msg=text)
}
