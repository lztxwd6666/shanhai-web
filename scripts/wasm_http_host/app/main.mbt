///|
#derive(@json.FromJson)
struct Incoming {
  verb : String
  target : String
  media : String
  body : String
}

///|
#derive(@json.ToJson)
struct Outgoing {
  status : Int32
  headers : Array[(String, String)]
  head_length : Int32?
  body : String
}

///|
suberror BridgeError {
  InvalidMethod(String)
  FrameLength(Int32)
  BodyLength(Int32)
}

///|
/// One application instance owns a bounded, immutable note across requests.
fn notes() -> @web.App {
  let slot : @ref.Ref[Bytes?] = @ref.Ref(None)
  @web.App::new()
  .try_post("/notes", req => {
    guard req.header("Content-Type") == Some("application/octet-stream") else {
      return @web.Response::text("expected application/octet-stream").status(
        415,
      )
    }
    guard slot.val is None else {
      return @web.Response::text("note exists").status(409)
    }
    slot.val = Some(req.body())
    @web.Response::text("created").status(201).header("Location", "/notes/1")
  })
  .try_get("/notes/1", _ => {
    match slot.val {
      Some(note) =>
        @web.Response::bytes(note).header(
          "Content-Type", "application/octet-stream",
        )
      None => @web.Response::text("no note yet").status(404)
    }
  })
}

///|
/// Pass only the loopback fixture's method, target, media type and body.
/// TestKit dispatches through App::handle, keeping its usual async deadline.
async fn dispatch(app : @web.App, req : Incoming) -> Outgoing {
  guard @http.Method::parse(req.verb) is Some(verb) else {
    raise InvalidMethod(req.verb)
  }
  let body = @base64.decode(req.body)
  guard body.length() <= 4096 else { raise BodyLength(body.length()) }
  let result = @testkit.TestRequest::new(verb, req.target)
    .with_header("Content-Type", req.media)
    .with_body(body)
    .send(app, max_response_bytes=4096)
  let headers = []
  for name in ["Content-Type", "Allow", "Location"] {
    if result.header(name) is Some(value) {
      headers.push((name, value))
    }
  }
  let head_length = if verb is @http.Head {
    result.content_length().map(length => length.to_int())
  } else {
    None
  }
  {
    status: result.status(),
    headers,
    head_length,
    body: @base64.encode(result.body()),
  }
}

///|
async fn main {
  let app = notes()
  while @stdio.stdin.peek() is Some(_) {
    let prefix = @stdio.stdin.read_exactly(2)
    let size = prefix[0].to_int() * 256 + prefix[1].to_int()
    guard size > 0 && size <= 8192 else { raise FrameLength(size) }
    let frame = @utf8.decode(@stdio.stdin.read_exactly(size))
    let request : Incoming = @json.from_json(@json.parse(frame))
    let response = dispatch(app, request)
    @stdio.stdout.text.write_string(@json.to_json(response).stringify() + "\n")
  }
}
