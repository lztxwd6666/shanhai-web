///|
/// One parsed `Accept-Language` range. `tag = None` is the wildcard.
priv struct LanguageRange {
  tag : String?
  /// Weight in thousandths, 0..1000.
  quality : Int32
}

///|
/// Parse one comma-separated item into a range, or `None` when its tag or
/// weight is malformed. A malformed item is dropped without touching the rest.
fn parse_range(item : StringView) -> LanguageRange? {
  let (range_text, params) = match item.split_once(";") {
    Some(pair) => pair
    None => (item, "")
  }
  let text = range_text.trim()
  let tag = if text == "*" {
    None
  } else {
    match LanguageTag::parse(text) {
      Some(tag) => Some(tag.text())
      None => return None
    }
  }
  // No `q` parameter means the maximum weight.
  let mut quality : Int32 = 1000
  for param in params.split(";") {
    let p = param.trim()
    if p.length() == 0 {
      continue
    }
    let (name, value) = match p.split_once("=") {
      Some(pair) => pair
      None => (p, "")
    }
    // Parameter names are case-insensitive; the last `q` wins. The value is
    // parsed strictly, whitespace included, per the qvalue grammar.
    if @util.eq_ignore_case(name.trim(), "q") {
      match @util.parse_qvalue(value) {
        Some(q) => quality = q
        None => return None
      }
    }
  }
  Some({ tag, quality, })
}

///|
/// Parse an `Accept-Language` field value, dropping malformed items and
/// sorting the rest by weight, most preferred first. Equal weights keep the
/// field order.
fn parse_ranges(header : StringView) -> Array[LanguageRange] {
  let ranges = []
  for item in @http.split_list(header) {
    match parse_range(item) {
      Some(range) => ranges.push(range)
      None => ()
    }
  }
  ranges.mut_view().stable_sort_by(fn(a, b) { b.quality - a.quality })
  ranges
}

///|
/// The fallback chain for a tag, most specific first: `zh-hant-tw` becomes
/// `[zh-hant-tw, zh-hant, zh]`.
fn truncations(tag : StringView) -> Array[String] {
  let mut current = tag.to_owned()
  let out = [current]
  while true {
    match current.rev_find("-") {
      Some(i) => {
        current = current[:i].to_owned()
        out.push(current)
      }
      None => break
    }
  }
  out
}

///|
/// Whether `candidate` is `t` or a more specific tag under it: `en-GB` starts
/// with the subtag `en`, but `english` does not.
fn starts_with_subtag(candidate : StringView, t : StringView) -> Bool {
  if !candidate.has_prefix(t) {
    return false
  }
  candidate.length() == t.length() || candidate.code_unit_at(t.length()) == 45
}
