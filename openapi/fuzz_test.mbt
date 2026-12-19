///|
/// Deterministic pseudo-random inputs for OpenAPI metadata robustness tests.
/// No time- or OS-seeded randomness: every failure is reproducible.
struct OpenApiFuzzRng {
  mut state : Int32
}

///|
fn OpenApiFuzzRng::new(seed : Int32) -> OpenApiFuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn OpenApiFuzzRng::next(self : OpenApiFuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn OpenApiFuzzRng::below(self : OpenApiFuzzRng, bound : Int32) -> Int32 {
  let raw = self.next()
  ((raw >> 1) & 0x7FFF) % bound
}

///|
let openapi_fuzz_pieces : Array[String] = [
  "a", "Z", "0", "-", "_", ".", " ", "\t", "\r", "\n", "\u{0000}", "\u{001f}", "é",
  "山海", "😀", "(", ")", "<", ">", "@", ",", ";", ":", "\\", "\"", "/", "?",
  "=", "{", "}", "[", "]", "%", "~", "+", "*", "\u{007f}", "Item", "Accept", "Content-Type",
  "Authorization", "X-Trace",
]

///|
fn openapi_fuzz_text(rng : OpenApiFuzzRng, max_pieces : Int32) -> String {
  let count = rng.below(max_pieces + 1)
  let out = StringBuilder()
  for _ in 0..<count {
    out.write_string(
      openapi_fuzz_pieces[rng.below(openapi_fuzz_pieces.length())],
    )
  }
  out.to_string()
}

///|
fn openapi_fuzz_kind(rng : OpenApiFuzzRng) -> @validation.JsonKind {
  match rng.below(6) {
    0 => @validation.JsonKind::Null
    1 => @validation.JsonKind::Boolean
    2 => @validation.JsonKind::Number
    3 => @validation.JsonKind::String
    4 => @validation.JsonKind::Array
    _ => @validation.JsonKind::Object
  }
}

///|
fn openapi_fuzz_fields(
  rng : OpenApiFuzzRng,
  max_count : Int32,
) -> Array[@validation.JsonField] {
  let fields : Array[@validation.JsonField] = []
  for _ in 0..<rng.below(max_count + 1) {
    fields.push({
      name: openapi_fuzz_text(rng, 3),
      kind: openapi_fuzz_kind(rng),
      required: rng.below(2) == 0,
    })
  }
  fields
}

///|
fn openapi_expected_header_tag(
  fields : ArrayView[@validation.JsonField],
) -> String {
  let seen : Array[String] = []
  for field in fields {
    let name = field.name
    if name.trim().is_empty() {
      return "blank"
    }
    if !@http.is_token(name) {
      return "invalid"
    }
    for reserved in ["accept", "content-type", "authorization"] {
      if @http.ascii_eq_ignore_case(name, reserved) {
        return "reserved"
      }
    }
    for previous in seen {
      if @http.ascii_eq_ignore_case(previous, name) {
        return "duplicate"
      }
    }
    if !(field.kind is @validation.JsonKind::String) {
      return "kind"
    }
    seen.push(name)
  }
  "ok"
}

///|
fn openapi_call_header(
  fields : ArrayView[@validation.JsonField],
) -> (String, Map[String, @json.Json]) {
  let operation : Map[String, @json.Json] = Map([])
  let tag = try {
    @openapi.attach_header_parameters(operation, fields)
    "ok"
  } catch {
    @openapi.NamedHeaderError::BlankParameterName => "blank"
    @openapi.NamedHeaderError::DuplicateParameter(_) => "duplicate"
    @openapi.NamedHeaderError::UnsupportedKind(_) => "kind"
    @openapi.NamedHeaderError::InvalidName(_) => "invalid"
    @openapi.NamedHeaderError::ReservedName(_) => "reserved"
  }
  (tag, operation)
}

///|
test "fuzz: header parameters are deterministic, explicit, and bounded" {
  let rng = OpenApiFuzzRng::new(0x51A7)
  for _ in 0..<200 {
    let fields = openapi_fuzz_fields(rng, 4)
    let expected = openapi_expected_header_tag(fields)
    let (first, operation) = openapi_call_header(fields)
    assert_eq(first, expected)
    let (second, again) = openapi_call_header(fields)
    assert_eq(second, expected)
    if first == "ok" {
      assert_eq(
        @json.Json::object(operation).stringify(),
        @json.Json::object(again).stringify(),
      )
      let total = fields.fold(init=0, (n, field) => n + field.name.length())
      assert_true(
        @json.Json::object(operation).stringify().length() <=
        1024 + 12 * total + 256 * fields.length(),
      )
      match operation.get("parameters") {
        Some(@json.Array(items)) => assert_eq(items.length(), fields.length())
        None => assert_true(fields.is_empty())
        _ => fail("unexpected parameters shape")
      }
    } else {
      assert_true(operation.is_empty())
    }
  }
  // Explicit boundary cases: blank, control, reserved, non-token, kind, duplicate.
  let edges : Array[Array[@validation.JsonField]] = [
    [{ name: "", kind: String, required: false, }],
    [{ name: " \t\n", kind: String, required: true, }],
    [{ name: "X-\u{0000}bad", kind: String, required: false, }],
    [{ name: "a b", kind: String, required: false, }],
    [{ name: "a:b", kind: String, required: false, }],
    [{ name: "ACCEPT", kind: String, required: false, }],
    [{ name: "content-TYPE", kind: String, required: false, }],
    [{ name: "Authorization", kind: String, required: false, }],
    [{ name: "X-Ok", kind: Number, required: false, }],
    [
      { name: "X-Ok", kind: String, required: false, },
      { name: "x-ok", kind: String, required: true, },
    ],
    [{ name: "x".repeat(4096), kind: String, required: false, }],
  ]
  for fields in edges {
    let expected = openapi_expected_header_tag(fields[:])
    let (actual, operation) = openapi_call_header(fields[:])
    assert_eq(actual, expected)
    if actual == "ok" {
      assert_true(
        @json.Json::object(operation).stringify().length() <=
        1024 + 12 * 4096 + 512,
      )
    }
  }
  let many : Array[@validation.JsonField] = []
  for i in 0..<500 {
    many.push({
      name: "X-Field-\{i}",
      kind: @validation.JsonKind::String,
      required: false,
    })
  }
  let (tag, operation) = openapi_call_header(many[:])
  assert_eq(tag, "ok")
  assert_true(@json.Json::object(operation).stringify().length() <= 200_000)
}

///|
fn openapi_expected_query_tag(
  fields : ArrayView[@validation.JsonField],
) -> String {
  let seen : Array[String] = []
  for field in fields {
    let name = field.name
    if name.trim().is_empty() {
      return "blank"
    }
    if seen.contains(name) {
      return "duplicate"
    }
    if !(field.kind is @validation.JsonKind::String) {
      return "kind"
    }
    seen.push(name)
  }
  "ok"
}

///|
test "fuzz: query parameters and route names reject only documented errors" {
  let app = @web.App::new()
    .try_get("/items", _ => @web.Response::text("ok"))
    .name_route("listItems", @http.Get, "/items")
  let responses : Array[@openapi.ResponseDescription] = [
    { status: 200, description: "OK", },
  ]
  let rng = OpenApiFuzzRng::new(0x7A11)
  for _ in 0..<150 {
    let fields = openapi_fuzz_fields(rng, 4)
    let query_expected = openapi_expected_query_tag(fields[:])
    let call = fn(route : String) -> (String, String?) raise {
      let outcome = try {
        let document = @openapi.named_get_query_paths(
          app,
          route,
          fields[:],
          responses[:],
        )
        ("ok", Some(document.stringify()))
      } catch {
        @openapi.NamedQueryError::BlankParameterName => ("blank", None)
        @openapi.NamedQueryError::DuplicateParameter(_) => ("duplicate", None)
        @openapi.NamedQueryError::UnsupportedKind(_) => ("kind", None)
        @openapi.NamedOperationError::UnknownRouteName(_) => ("unknown", None)
        error => raise error
      }
      outcome
    }
    let (first, text) = call("listItems")
    assert_eq(first, query_expected)
    let (second, again) = call("listItems")
    assert_eq(second, query_expected)
    if first == "ok" {
      assert_eq(text, again)
      match text {
        Some(serialized) =>
          assert_true(
            serialized.length() <=
            2048 +
            12 * fields.fold(init=0, (n, field) => n + field.name.length()) +
            256 * fields.length(),
          )
        None => fail("ok query document was not serialized")
      }
    }
    let weird_route = openapi_fuzz_text(rng, 3)
    if weird_route != "listItems" {
      let (tag, _) = call(weird_route)
      assert_eq(tag, "unknown")
    }
  }
  // Explicit accepted duplicate spellings? Query names distinguish case.
  let distinct : Array[@validation.JsonField] = [
    { name: "X-Item", kind: String, required: true, },
    { name: "x-item", kind: String, required: false, },
  ]
  let accepted = try {
    let document = @openapi.named_get_query_paths(
      app,
      "listItems",
      distinct[:],
      responses[:],
    )
    Some(document.stringify())
  } catch {
    _ => None
  }
  assert_true(accepted is Some(_))
}

///|
fn openapi_expected_response_tag(
  responses : ArrayView[@openapi.ResponseDescription],
) -> String {
  if responses.is_empty() {
    return "empty"
  }
  let seen : Array[Int32] = []
  for response in responses {
    if response.status < 100 || response.status > 599 {
      return "status"
    }
    if seen.contains(response.status) {
      return "duplicate"
    }
    if response.description.trim().is_empty() {
      return "blank"
    }
    seen.push(response.status)
  }
  "ok"
}

///|
fn openapi_call_responses(
  responses : ArrayView[@openapi.ResponseDescription],
) -> (String, String?) {
  try {
    let document = @openapi.response_descriptions(responses)
    ("ok", Some(document.stringify()))
  } catch {
    @openapi.ResponseDescriptionError::EmptyResponses => ("empty", None)
    @openapi.ResponseDescriptionError::InvalidStatus(_) => ("status", None)
    @openapi.ResponseDescriptionError::DuplicateStatus(_) => ("duplicate", None)
    @openapi.ResponseDescriptionError::BlankDescription(_) => ("blank", None)
  }
}

///|
test "fuzz: response descriptions enforce bounded explicit status rules" {
  let rng = OpenApiFuzzRng::new(0x0B5D)
  let statuses : Array[Int32] = [
    -1, 0, 99, 100, 101, 199, 200, 204, 299, 300, 399, 400, 404, 499, 500, 599, 600,
    700,
  ]
  for _ in 0..<200 {
    let count = rng.below(5)
    let responses : Array[@openapi.ResponseDescription] = []
    for _ in 0..<count {
      let status = if rng.below(3) == 0 {
        rng.below(700)
      } else {
        statuses[rng.below(statuses.length())]
      }
      let description = if rng.below(4) == 0 {
        " \t\n"
      } else {
        openapi_fuzz_text(rng, 3)
      }
      responses.push({ status, description, })
    }
    let expected = openapi_expected_response_tag(responses[:])
    let (first, text) = openapi_call_responses(responses[:])
    assert_eq(first, expected)
    let (second, again) = openapi_call_responses(responses[:])
    assert_eq(second, expected)
    if first == "ok" {
      assert_eq(text, again)
      match text {
        Some(serialized) =>
          assert_true(
            serialized.length() <=
            1024 +
            12 *
            responses.fold(init=0, (n, item) => n + item.description.length()),
          )
        None => fail("ok responses were not serialized")
      }
    }
  }
  // Boundary: exact status and whitespace-only description.
  let edges : Array[Array[@openapi.ResponseDescription]] = [
    [],
    [{ status: 99, description: "x", }],
    [{ status: 100, description: "Continue", }],
    [{ status: 599, description: "Edge", }],
    [{ status: 600, description: "x", }],
    [{ status: 200, description: " \t\r\n", }],
    [{ status: 200, description: "a", }, { status: 200, description: "b", }],
    [{ status: 200, description: "a".repeat(4096), }],
  ]
  for responses in edges {
    let expected = openapi_expected_response_tag(responses[:])
    let (actual, _) = openapi_call_responses(responses[:])
    assert_eq(actual, expected)
  }
}

///|
test "fuzz: document titles, versions, and JSON object schemas stay total and bounded" {
  let app = @web.App::new()
    .try_get("/catalog", _ => @web.Response::text("ok"))
    .name_route("readCatalog", @http.Get, "/catalog")
  let declarations : Array[@openapi.NamedRouteContract] = [
    {
      name: "readCatalog",
      body: None,
      responses: [{ status: 200, description: "Catalog", }],
    },
  ]
  let rng = OpenApiFuzzRng::new(0x33C0)
  for _ in 0..<120 {
    let title = openapi_fuzz_text(rng, 2)
    let version = openapi_fuzz_text(rng, 2)
    let call = fn() -> (String, String?) raise {
      try {
        let document = @openapi.named_contract_routes_document(
          app,
          declarations[:],
          title~,
          version~,
        )
        ("ok", Some(document.stringify()))
      } catch {
        @openapi.NamedDocumentError::BlankTitle => ("title", None)
        @openapi.NamedDocumentError::BlankVersion => ("version", None)
        error => raise error
      }
    }
    let expected = if title.trim().is_empty() {
      "title"
    } else if version.trim().is_empty() {
      "version"
    } else {
      "ok"
    }
    let (first, text) = call()
    assert_eq(first, expected)
    let (second, again) = call()
    assert_eq(second, expected)
    if first == "ok" {
      assert_eq(text, again)
      match text {
        Some(serialized) =>
          assert_true(
            serialized.length() <=
            4096 + 12 * (title.length() + version.length()),
          )
        None => fail("ok document was not serialized")
      }
    }
  }
  // Overlong nonblank title/version: accepted, bounded, deterministic.
  let long_title = "T".repeat(4096)
  let long_version = "1.2.3".repeat(512)
  let long = @openapi.named_contract_routes_document(
    app,
    declarations[:],
    title=long_title,
    version=long_version,
  ) catch {
    _ => fail("long nonblank title and version should serialize")
  }
  assert_true(long.stringify().length() <= 8192 + 12 * (4096 + 3072))
  let blank_title = try {
    ignore(
      @openapi.named_contract_routes_document(
        app,
        declarations[:],
        title="\t \n",
        version="1",
      ),
    )
    ""
  } catch {
    @openapi.NamedDocumentError::BlankTitle => "title"
    error => raise error
  }
  assert_eq(blank_title, "title")
  // JSON object schema fuzz: duplicate names and null-only properties are the
  // only documented errors; successful schemas are bounded and deterministic.
  for _ in 0..<150 {
    let fields = openapi_fuzz_fields(rng, 4)
    let expected = try {
      let schema = @validation.json_object_schema(fields[:])
      let contract = @validation.JsonObjectContract::new(fields[:])
      assert_eq(contract.schema().stringify(), schema.stringify())
      assert_true(
        schema.stringify().length() <=
        1024 +
        12 * fields.fold(init=0, (n, field) => n + field.name.length()) +
        128 * fields.length(),
      )
      "ok"
    } catch {
      @validation.JsonObjectSchemaError::DuplicateProperty(_) => "duplicate"
      @validation.JsonObjectSchemaError::UnsupportedNullProperty(_) => "null"
      error => raise error
    }
    let actual = openapi_expected_schema_tag(fields[:])
    assert_eq(actual, expected)
  }
}

///|
fn openapi_expected_schema_tag(
  fields : ArrayView[@validation.JsonField],
) -> String {
  let seen : Array[String] = []
  for field in fields {
    if seen.contains(field.name) {
      return "duplicate"
    }
    seen.push(field.name)
    if field.kind is @validation.JsonKind::Null {
      return "null"
    }
  }
  "ok"
}
