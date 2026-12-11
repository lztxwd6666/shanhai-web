///|
/// The authority-to-Host mapping is package-private, so it is pinned by a
/// whitebox test.

///|
test "apply_authority replaces a conflicting Host" {
  let headers = @http.Headers::new()
  headers.add("host", "attacker.example")
  apply_authority(headers, Some("victim.example"))
  assert_eq(headers.get("host"), Some("victim.example"))
}

///|
test "apply_authority adds the Host when there is none" {
  let headers = @http.Headers::new()
  apply_authority(headers, Some("victim.example"))
  assert_eq(headers.get("host"), Some("victim.example"))
}

///|
test "apply_authority keeps the Host when there is no authority" {
  let headers = @http.Headers::new()
  headers.add("host", "attacker.example")
  apply_authority(headers, None)
  assert_eq(headers.get("host"), Some("attacker.example"))
}

///|
test "apply_authority keeps the Host when the authority is empty" {
  let headers = @http.Headers::new()
  headers.add("host", "attacker.example")
  apply_authority(headers, Some(""))
  assert_eq(headers.get("host"), Some("attacker.example"))
}

///|
test "apply_authority drops a duplicate Host field" {
  let headers = @http.Headers::new()
  headers.add("Host", "attacker.example")
  headers.add("host", "attacker.example")
  apply_authority(headers, Some("victim.example"))
  assert_eq(headers.get_all("host").length(), 1)
  assert_eq(headers.get("host"), Some("victim.example"))
}
