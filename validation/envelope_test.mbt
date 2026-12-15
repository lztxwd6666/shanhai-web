///|
/// The envelope is one function's output, so the test asserts the whole
/// serialized string rather than a parsed shape.
test "envelope_is_byte_exact" {
  let errors = [
    Violation::{
      path: ["a", "b/c", "d~e"],
      code: "length",
      args: Map([("max", @json.Json::number(3.0))]),
    },
  ]
  assert_eq(
    errors_to_json(errors).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a/b~1c/d~0e\",\"code\":\"length\",\"args\":{\"max\":3}}]}",
  )
  // No errors is still a well-formed envelope.
  assert_eq(
    errors_to_json([]).stringify(),
    "{\"schema_version\":1,\"errors\":[]}",
  )
  // Two errors keep declaration order.
  assert_eq(
    errors_to_json([
      Violation::{ path: ["age"], code: "missing", args: Map([]), },
      Violation::{
        path: ["name"],
        code: "length",
        args: Map([("max", @json.Json::number(10.0))]),
      },
    ]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/age\",\"code\":\"missing\",\"args\":{}},{\"path\":\"/name\",\"code\":\"length\",\"args\":{\"max\":10}}]}",
  )
}

///|
/// `path` holds unescaped tokens; rendering is RFC 6901, and JSON escaping is
/// a second, independent layer.
test "envelope_escapes_json_pointer" {
  let render = fn(path : Array[String]) {
    errors_to_json([Violation::{ path, code: "missing", args: Map([]), }]).stringify()
  }
  // The root is the empty pointer, not `/`.
  assert_eq(
    render([]),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"\",\"code\":\"missing\",\"args\":{}}]}",
  )
  // One empty token is `/`.
  assert_eq(
    render([""]),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/\",\"code\":\"missing\",\"args\":{}}]}",
  )
  // `~` goes to `~0` before `/` goes to `~1`, so a literal `~1` in the input
  // does not collapse into a separator.
  assert_eq(
    render(["~", "/"]),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/~0/~1\",\"code\":\"missing\",\"args\":{}}]}",
  )
  assert_eq(
    render(["~1"]),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/~01\",\"code\":\"missing\",\"args\":{}}]}",
  )
  // JSON metacharacters are escaped by the JSON layer, after pointer escaping.
  assert_eq(
    render(["a\"b\\c"]),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\\\"b\\\\c\",\"code\":\"missing\",\"args\":{}}]}",
  )
}

///|
/// `message` is appended after `args` only when the translator returns
/// `Some`; a translator returning `None` leaves the bytes untouched.
test "translator_appends_message_none_keeps_bytes" {
  let errors = [Violation::{ path: ["name"], code: "length", args: Map([]), }]
  assert_eq(
    errors_to_json(errors, message=fn(_) { Some("too long") }).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/name\",\"code\":\"length\",\"args\":{},\"message\":\"too long\"}]}",
  )
  // Returning `None` means "this one is not translated": the envelope equals
  // the neutral one byte for byte.
  assert_eq(
    errors_to_json(errors, message=fn(_) { None }).stringify(),
    errors_to_json(errors).stringify(),
  )
  // The translator sees the record, so it can branch on code: a mixed list
  // gets a message only where the closure returned one.
  let mixed = [
    Violation::{ path: ["age"], code: "missing", args: Map([]), },
    Violation::{
      path: ["name"],
      code: "length",
      args: Map([("max", @json.Json::number(10.0))]),
    },
  ]
  assert_eq(
    errors_to_json(mixed, message=fn(error) {
      match error.code {
        "length" =>
          Some("too long: max " + error.args.get("max").unwrap().stringify())
        _ => None
      }
    }).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/age\",\"code\":\"missing\",\"args\":{}},{\"path\":\"/name\",\"code\":\"length\",\"args\":{\"max\":10},\"message\":\"too long: max 10\"}]}",
  )
}

///|
/// The six initial codes and their `args` keys are a convention, not a type;
/// these byte assertions are what keeps the convention stable.
test "code_args_table" {
  let render = fn(violation : Violation) {
    errors_to_json([violation]).stringify()
  }
  assert_eq(
    render(Violation::{ path: ["a"], code: "missing", args: Map([]), }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"missing\",\"args\":{}}]}",
  )
  assert_eq(
    render(Violation::{
      path: ["a"],
      code: "length",
      args: Map([
        ("min", @json.Json::number(1.0)),
        ("max", @json.Json::number(9.0)),
      ]),
    }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"length\",\"args\":{\"min\":1,\"max\":9}}]}",
  )
  assert_eq(
    render(Violation::{
      path: ["a"],
      code: "range",
      args: Map([("min", @json.Json::number(0.0))]),
    }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"range\",\"args\":{\"min\":0}}]}",
  )
  assert_eq(
    render(Violation::{
      path: ["a"],
      code: "one_of",
      args: Map([("allowed", @json.Json::array([@json.Json::string("x")]))]),
    }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"one_of\",\"args\":{\"allowed\":[\"x\"]}}]}",
  )
  assert_eq(
    render(Violation::{
      path: ["a"],
      code: "pattern",
      args: Map([("pattern", @json.Json::string("^[a-z]+$"))]),
    }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"pattern\",\"args\":{\"pattern\":\"^[a-z]+$\"}}]}",
  )
  assert_eq(
    render(Violation::{
      path: ["a"],
      code: "cross_field",
      args: Map([("fields", @json.Json::array([@json.Json::string("b")]))]),
    }),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"cross_field\",\"args\":{\"fields\":[\"b\"]}}]}",
  )
}

///|
/// An exact integer larger than 2^53 is a decimal string in `args`, because
/// `Int64`'s ToJson is a string. This pins the trap on both sides.
test "int64_args_pin_to_decimal_string" {
  assert_eq(
    @json.to_json(9007199254740993L).stringify(),
    "\"9007199254740993\"",
  )
  assert_eq(
    errors_to_json([
      Violation::{
        path: ["a"],
        code: "range",
        args: Map([("max", @json.to_json(9007199254740993L))]),
      },
    ]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/a\",\"code\":\"range\",\"args\":{\"max\":\"9007199254740993\"}}]}",
  )
}

///|
test "rendered arguments survive reuse of nested rule data" {
  let bounds : Map[String, @json.Json] = { "min": 1, "max": 10 }
  let rules = [@json.Json::object(bounds)]
  let error = Violation::{
    path: ["qty"],
    code: "stock",
    args: { "rules": @json.Json::array(rules) },
  }
  let envelope = errors_to_json([error])
  bounds["max"] = 20
  rules.push(@json.null)
  error.args["unit"] = "kg"
  assert_eq(
    envelope.stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/qty\",\"code\":\"stock\",\"args\":{\"rules\":[{\"min\":1,\"max\":10}]}}]}",
  )
}

///|
test "translation edits stay local even when the translator returns None" {
  let error = one_of(["state"], "pending", ["draft", "ready"]).unwrap()
  let neutral = errors_to_json([error]).stringify()
  let translated = errors_to_json([error], message=fn(detail) {
    detail.path[0] = "State"
    if detail.args.get("allowed") is Some(@json.Array(choices)) {
      choices[0] = "Draft"
    }
    detail.args["label"] = "Status"
    None
  })
  assert_eq(translated.stringify(), neutral)
  assert_eq(errors_to_json([error]).stringify(), neutral)
}

///|
test "translating one row cannot change the rest of a form's machine errors" {
  let bounds : Map[String, @json.Json] = { "max": 10 }
  let errors = [
    Violation::{ path: ["guests", "0", "name"], code: "length", args: bounds, },
    Violation::{ path: ["guests", "1", "name"], code: "length", args: bounds, },
  ]
  let neutral = errors_to_json(errors).stringify()
  let seen = []
  let rendered = errors_to_json(errors, message=fn(detail) {
    seen.push((detail.path[1], detail.args.get("max")))
    if detail.path[1] == "0" {
      // Prepare the shared rule for the next validation, not this result.
      bounds["max"] = 12
    }
    None
  })
  assert_eq(rendered.stringify(), neutral)
  assert_eq(seen, [
    ("0", Some(@json.Json::number(10.0))),
    ("1", Some(@json.Json::number(10.0))),
  ])
}
