///|
/// `application/x-www-form-urlencoded` decoding.
///
/// The format is a query string in a body, so it reuses the query decoder
/// (`+` means space, `%XX` is an escape). Keeping it in `http/` means a form
/// body is parsed with the same rules whether it arrives in a URL or a request.
pub struct Form {
  fields : Array[(String, String)]
}

///|
/// Parse a form-encoded body.
///
/// A malformed percent escape is a client error, so it raises rather than
/// silently dropping the field.
pub fn Form::parse(body : BytesView) -> Form raise UriError {
  let pairs = []
  let text = @utf8.decode(body) catch { _ => raise UriError::BadUtf8 }
  for part in text.split("&") {
    if part.length() == 0 {
      continue
    }
    let (raw_key, raw_value) = match part.find("=") {
      Some(i) => (part[:i], part[i + 1:])
      None => (part, "")
    }
    pairs.push((form_decode(raw_key), form_decode(raw_value)))
  }
  { fields: pairs, }
}

///|
/// The first value for a key.
pub fn Form::get(self : Form, key : StringView) -> String? {
  for pair in self.fields {
    let (k, v) = pair
    if k == key.to_owned() {
      return Some(v)
    }
  }
  None
}

///|
/// Every value for a key, in order (a form may repeat a field name).
pub fn Form::get_all(self : Form, key : StringView) -> Array[String] {
  let out = []
  for pair in self.fields {
    let (k, v) = pair
    if k == key.to_owned() {
      out.push(v)
    }
  }
  out
}

///|
/// The number of fields.
pub fn Form::length(self : Form) -> Int32 {
  self.fields.length()
}

///|
/// All pairs in submission order.
pub fn Form::fields(self : Form) -> Array[(String, String)] {
  self.fields
}

///|
test "parse a form body" {
  let form = Form::parse(b"name=ada+lovelace&lang=mo&empty=") catch {
    _ => fail("parse")
  }
  assert_eq(form.get("name"), Some("ada lovelace"))
  assert_eq(form.get("lang"), Some("mo"))
  assert_eq(form.get("empty"), Some(""))
  assert_eq(form.get("missing"), None)
}

///|
test "repeated fields are all kept" {
  let form = Form::parse(b"tag=a&tag=b&tag=c") catch { _ => fail("parse") }
  assert_eq(form.get_all("tag"), ["a", "b", "c"])
  assert_eq(form.get("tag"), Some("a"))
}

///|
test "percent escapes decode" {
  let form = Form::parse(b"q=100%25&p=a%20b") catch { _ => fail("parse") }
  assert_eq(form.get("q"), Some("100%"))
  assert_eq(form.get("p"), Some("a b"))
}

///|
test "a bad escape is a client error" {
  let r = try {
    ignore(Form::parse(b"a=%zz"))
    false
  } catch {
    UriError::BadEscape(_) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}
