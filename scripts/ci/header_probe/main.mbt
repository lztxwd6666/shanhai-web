///|
/// Exercise `Headers::add` with the field named by argv[1].
///
/// `Headers::add` aborts on a field that cannot go on the wire, which is the
/// point: a handler that sets an invalid header must fail loudly rather than
/// have the serializer drop it silently. An abort cannot be caught in-process,
/// so the assertion lives outside: scripts/ci/header_abort_test.py runs this
/// binary with a hostile field and with a valid one, and requires the first to
/// die and the second to exit 0.
fn main {
  let args = @env.args()
  let case = if args.length() > 1 { args[1] } else { "" }
  let headers = @http.Headers::new()
  match case {
    "valid" => headers.add("X-Ok", "fine")
    "name" => headers.add("X\r\nInjected", "1")
    "value" => headers.add("X-Evil", "a\r\nX-Injected: yes")
    _ => {
      eprintln("usage: header_probe <valid|name|value>")
      return
    }
  }
  println("added \{headers.length()} field(s)")
}
