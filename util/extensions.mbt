///|
/// A request-scoped, string-keyed bag for middleware to communicate with
/// handlers (authenticated user id, request id, start time, ...).
///
/// Values are strings because that is what survives a move into a response
/// header unchanged; a middleware that needs a rich value should expose its own
/// typed wrapper reading from here.
pub struct Extensions {
  data : Map[String, String]
}

///|
pub fn Extensions::new() -> Extensions {
  { data: Map([]), }
}

///|
pub fn Extensions::set(self : Extensions, key : String, value : String) -> Unit {
  self.data[key] = value
}

///|
pub fn Extensions::get(self : Extensions, key : StringView) -> String? {
  self.data.get(key.to_owned())
}

///|
pub fn Extensions::remove(self : Extensions, key : StringView) -> Unit {
  let k = key.to_owned()
  self.data.remove(k)
}

///|
pub fn Extensions::contains(self : Extensions, key : StringView) -> Bool {
  self.data.contains(key.to_owned())
}

///|
test "extensions" {
  let e = Extensions::new()
  e.set("user", "ada")
  assert_eq(e.get("user"), Some("ada"))
  assert_true(e.contains("user"))
  e.remove("user")
  assert_eq(e.get("user"), None)
}
