///|
/// HTML templates, escaped by default.
///
/// A template is a list of literal text and interpolations. `render` escapes
/// every interpolation according to its context, so the unsafe path is the one
/// a caller has to name.
///
/// A full engine (loops, conditionals, inheritance) is not here: MoonBit has no
/// macros, so a template language would have to be interpreted at run time, and
/// that is a different project from a web framework. What this covers is the
/// common case — a page assembled from text and values.
///
/// Auto-escaping is context-blind unless the caller says otherwise: a
/// `ValueIn(Context::Url)` inside `href="…"` is percent-encoded but is not
/// scheme-checked. For an untrusted URL, call `safe_url_href` and insert the
/// result as `Trusted`, or check the scheme yourself.
pub(all) enum Piece {
  /// Literal markup, written by the developer, not escaped.
  Text(String)
  /// A value, escaped for HTML text and quoted attributes on render.
  Value(String)
  /// A value, escaped for the named context on render.
  ///
  /// `ValueIn(Context::Url, v)` is the same as `Value(v)` when the context is
  /// `Html`; the other contexts differ only in which characters they neutralize.
  ValueIn(Context, String)
  /// Markup the caller has vouched for; rendered as-is.
  ///
  /// This is the unsafe path and the only one that can emit raw `<`. A value
  /// that reaches a `Trusted` piece must already be safe for its position: no
  /// escaping happens here.
  Trusted(String)
}

///|
/// Build a template from a snapshot of its pieces in order.
///
/// The caller can reuse or clear the input array without changing this
/// template.
pub fn Template::new(pieces : Array[Piece]) -> Template {
  { pieces: pieces.copy(), }
}

///|
pub struct Template {
  pieces : Array[Piece]
}

///|
/// Snapshot the pieces of multiple templates in order, without rendering them.
///
/// An empty list gives an empty template. Each piece keeps its original
/// context; composition does not infer a context from surrounding markup.
pub fn Template::concat(fragments : Array[Template]) -> Template {
  let pieces = []
  for fragment in fragments {
    pieces.append(fragment.pieces[:])
  }
  { pieces, }
}

///|
/// Join template fragments with a separator between adjacent fragments.
///
/// An empty or single-fragment list ignores the separator. The result owns
/// its piece list and preserves each piece's original escaping context.
pub fn Template::join(
  fragments : Array[Template],
  separator~ : Template,
) -> Template {
  let pieces = []
  for index, fragment in fragments {
    if index > 0 {
      pieces.append(separator.pieces[:])
    }
    pieces.append(fragment.pieces[:])
  }
  { pieces, }
}

///|
/// Render with escaping.
///
/// `Text` and `Trusted` are written as-is; `Value` is HTML-escaped and
/// `ValueIn(ctx, v)` is escaped for `ctx` via `escape`. Every piece is
/// concatenated in order and decoded as UTF-8 once at the end.
pub fn Template::render(self : Template) -> String {
  @utf8.decode_lossy(self.render_bytes())
}

///|
fn Template::render_bytes(self : Template) -> Bytes {
  let out = @buffer.Buffer()
  for piece in self.pieces {
    out.write_string_utf8(render_piece(piece))
  }
  out.to_bytes()
}

///|
fn render_piece(piece : Piece) -> String {
  match piece {
    Text(t) | Trusted(t) => t
    Value(v) => escape_html(v)
    ValueIn(ctx, v) => escape(ctx, v)
  }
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

///|
test "ValueIn uses its context and Value stays Html" {
  let t = Template::new([
    Piece::Text("<a href=\""),
    Piece::ValueIn(Context::Url, "a b&c=d"),
    Piece::Text("\">"),
    Piece::Value("\" onmouseover=alert(1) x=\""),
    Piece::Text("</a>"),
  ])
  assert_eq(
    t.render(),
    "<a href=\"a%20b%26c%3Dd\">&quot; onmouseover=alert(1) x=&quot;</a>",
  )
}

///|
/// Render the same escaped HTML as render, encoded as UTF-8 bytes.
/// Use this for byte caches or response bodies that do not need a String.
pub fn Template::render_utf8(self : Template) -> Bytes {
  normalize_rendered_utf8(self.render_bytes())
}

///|
/// Snapshot the ordered piece descriptors, then lazily render one UTF-8 chunk
/// per nonempty piece. For well-formed Unicode, joining the chunks yields the
/// same bytes as render_utf8 without allocating the whole rendered output.
/// Ill-formed UTF-16 is normalized per piece here, rather than after
/// concatenation. A chunk may be as large as its escaped piece.
pub fn Template::render_chunks(self : Template) -> Iter[Bytes] {
  self.pieces
  .copy()
  .iter()
  .filter_map(piece => {
    let text = render_piece(piece)
    if text.is_empty() {
      None
    } else {
      let out = @buffer.Buffer()
      out.write_string_utf8(text)
      Some(normalize_rendered_utf8(out.to_bytes()))
    }
  })
}

///|
fn normalize_rendered_utf8(bytes : Bytes) -> Bytes {
  // Buffer::write_string_utf8 may emit an unpaired UTF-16 surrogate as
  // ED A0..BF 80..BF. Normalize that exceptional case via the existing
  // lossy decoder, so bytes and String output agree even then.
  for i in 0..<(bytes.length() - 1) {
    if bytes[i].to_int() == 0xed && bytes[i + 1].to_int() >= 0xa0 {
      return @utf8.encode(@utf8.decode_lossy(bytes))
    }
  }
  bytes
}
