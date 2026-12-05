///|
/// HTML templates, escaped by default.
///
/// A template is a list of literal text and interpolations. `render` escapes
/// every interpolation unless it is explicitly trusted, which means the unsafe
/// path is the one a caller has to name.
///
/// A full engine (loops, conditionals, inheritance) is not here: MoonBit has no
/// macros, so a template language would have to be interpreted at run time, and
/// that is a different project from a web framework. What this covers is the
/// common case — a page assembled from text and values.
pub(all) enum Piece {
  /// Literal markup, written by the developer, not escaped.
  Text(String)
  /// A value, escaped on render.
  Value(String)
  /// Markup the caller has vouched for; rendered as-is.
  Trusted(String)
}

///|
/// Build a template from alternating text and values.
pub fn Template::new(pieces : Array[Piece]) -> Template {
  { pieces, }
}

///|
pub struct Template {
  pieces : Array[Piece]
}

///|
/// Render with escaping.
pub fn Template::render(self : Template) -> String {
  let out = @buffer.Buffer()
  for piece in self.pieces {
    match piece {
      Text(t) => out.write_string_utf8(t)
      Value(v) => out.write_string_utf8(escape_html(v))
      Trusted(t) => out.write_string_utf8(t)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Escape the five characters that can break out of HTML text or an attribute.
pub fn escape_html(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    match c {
      '<' => out.write_string_utf8("&lt;")
      '>' => out.write_string_utf8("&gt;")
      '&' => out.write_string_utf8("&amp;")
      '"' => out.write_string_utf8("&quot;")
      '\'' => out.write_string_utf8("&#39;")
      _ => out.write_char_utf8(c)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
test "values are escaped by default" {
  let t = Template::new([
    Piece::Text("<p>"),
    Piece::Value("<script>alert(1)</script>"),
    Piece::Text("</p>"),
  ])
  assert_eq(t.render(), "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>")
}

///|
test "trusted markup is rendered as-is" {
  let t = Template::new([Piece::Trusted("<b>x</b>")])
  assert_eq(t.render(), "<b>x</b>")
}

///|
test "attributes are escaped" {
  assert_eq(escape_html("\" onload=x=\""), "&quot; onload=x=&quot;")
  assert_eq(escape_html("a&b"), "a&amp;b")
  assert_eq(escape_html("it's"), "it&#39;s")
}

///|
test "adjacent pieces concatenate" {
  let t = Template::new([
    Piece::Text("Hello, "),
    Piece::Value("世界"),
    Piece::Text("!"),
  ])
  assert_eq(t.render(), "Hello, 世界!")
}
