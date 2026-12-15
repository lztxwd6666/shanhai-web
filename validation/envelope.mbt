///|
/// Escape one JSON Pointer reference token (RFC 6901): `~` becomes `~0`,
/// then `/` becomes `~1`.
///
/// The order is fixed. Escaping `/` first would turn the `~` of an already
/// escaped `~0` into `~01`, so `~` goes first.
fn escape_token(token : String) -> String {
  token.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
/// Render a path as a JSON Pointer.
///
/// The root is the empty string, so an empty path renders as `""` and a path
/// holding one empty token renders as `"/"`.
fn render_path(parts : Array[String]) -> String {
  let out = StringBuilder()
  for part in parts {
    out.write_char('/')
    out.write_string(escape_token(part))
  }
  out.to_string()
}

///|
/// A shallow map copy would still share arrays such as one_of's choices.
/// An identity transform rebuilds JSON containers without re-encoding numbers.
fn copy_args(args : Map[String, @json.Json]) -> Map[String, @json.Json] {
  let keep = @json.Replacer((_, value) => Some(value))
  args.map((_, value) => value.transform(keep))
}

///|
/// Render one violation as the wire object: `path`, `code`, `args`, and
/// `message` only when the translator produced one.
fn render_error(
  error : Violation,
  message : ((Violation) -> String?)?,
) -> @json.Json {
  let base = [
    ("path", @json.Json::string(render_path(error.path))),
    ("code", @json.Json::string(error.code)),
    ("args", @json.Json::object(copy_args(error.args))),
  ]
  let fields = match message {
    Some(translate) => {
      let detail = {
        ..error,
        path: error.path.copy(),
        args: copy_args(error.args),
      }
      match translate(detail) {
        Some(text) => base + [("message", @json.Json::string(text))]
        None => base
      }
    }
    None => base
  }
  @json.Json::object(Map(fields))
}

///|
/// Render a neutral, versioned JSON envelope for a handler to return as 422.
///
/// The envelope is `{"schema_version":1,"errors":[...]}`; each error carries
/// the JSON Pointer of the rejected value, a stable `code`, and the `args`
/// that explain it. `message` is an optional application-side translator: it
/// returns `Some(text)` for a human-readable line, or `None` to leave the
/// error untranslated. A translator that returns `None` (or no translator at
/// all) leaves the envelope byte-for-byte neutral. The envelope and the
/// translator each receive independent copies of mutable rule data.
///
/// `schema_version` is emitted by this package and never checked by a
/// server; the meaning of `path`, `code`, and `args` is what a version bump
/// would describe.
pub fn errors_to_json(
  errors : Array[Violation],
  message? : (Violation) -> String?,
) -> @json.Json {
  let items = errors.map(fn(error) { render_error(error, message) })
  @json.Json::object(
    Map([
      ("schema_version", @json.Json::number(1.0)),
      ("errors", @json.Json::array(items)),
    ]),
  )
}
