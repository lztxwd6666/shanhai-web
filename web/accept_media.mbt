///|
priv struct MediaRange {
  major : String
  minor : String
  rank : Int32
  q : Int32
}

///|
/// Select a bare media type (no offer parameters) from explicit offers in
/// server preference order. Missing Accept permits the first valid offer.
/// Effective quality is set by the most specific matching range; q=0
/// excludes the offer. Parameterized ranges except q do not match bare
/// offers. Duplicate ranges at equal specificity use the lowest weight. A
/// tie between offers keeps server order. None leaves the fallback
/// or 406 decision to the caller, who also owns Vary: Accept.
pub fn Request::negotiate_media_type(
  self : Request,
  offers : Array[String],
) -> String? {
  let fields = self.inner().headers().get_all("Accept")
  let ranges = []
  for field in fields {
    for item in media_accept_items(field) {
      if media_accept_range(item) is Some(range) {
        ranges.push(range)
      }
    }
  }
  let mut result = None
  let mut best = 0
  for offer in offers {
    guard media_pair(offer) is Some((major, minor)) &&
      !major.contains("*") &&
      !minor.contains("*") else {
      continue
    }
    if fields.is_empty() {
      return Some(offer)
    }
    let mut rank = -1
    let mut q = 0
    for range in ranges {
      if (range.major == "*" || @http.ascii_eq_ignore_case(range.major, major)) &&
        (range.minor == "*" || @http.ascii_eq_ignore_case(range.minor, minor)) {
        if range.rank > rank {
          rank = range.rank
          q = range.q
        } else if range.rank == rank && range.q < q {
          q = range.q
        }
      }
    }
    if q > best {
      best = q
      result = Some(offer)
    }
  }
  result
}

///|
fn media_pair(value : StringView) -> (StringView, StringView)? {
  guard value.split_once("/") is Some((major, minor)) &&
    @http.is_token(major) &&
    @http.is_token(minor) else {
    return None
  }
  Some((major, minor))
}

///|
fn media_accept_range(item : StringView) -> MediaRange? {
  let (media, q) = match item.split_once(";") {
    None => (item, 1000)
    Some((media, param)) => {
      guard @http.trim_field_ows(param).split_once("=") is Some((name, value)) &&
        @http.ascii_eq_ignore_case(@http.trim_field_ows(name), "q") &&
        !value.contains(";") else {
        return None
      }
      (media, @util.parse_qvalue(value).unwrap_or(0))
    }
  }
  guard media_pair(@http.trim_field_ows(media)) is Some((major, minor)) else {
    return None
  }
  let rank = if major == "*" && minor == "*" {
    0
  } else if major.contains("*") {
    return None
  } else if minor == "*" {
    1
  } else if minor.contains("*") {
    return None
  } else {
    2
  }
  Some({ major: major.to_owned(), minor: minor.to_owned(), rank, q, })
}

///|
/// A comma inside a quoted parameter does not introduce another range.
fn media_accept_items(field : String) -> Array[StringView] {
  let items = []
  let mut start = 0
  let mut quoted = false
  let mut escaped = false
  for i in 0..<field.length() {
    let c = field.unsafe_get(i)
    if escaped {
      escaped = false
    } else if quoted && c == 92 {
      escaped = true
    } else if c == 34 {
      quoted = !quoted
    } else if !quoted && c == 44 {
      items.push(field[start:i])
      start = i + 1
    }
  }
  if !quoted {
    items.push(field[start:])
  }
  items
}
