///|
test "reload diagnostics distinguish changed certificate slots" {
  let previous = [b"leaf", b"key", b"alternate", b"alternate-key"]
  assert_eq(reload_scope(previous, previous), None)
  assert_eq(
    reload_scope(previous, [b"new", b"key", b"alternate", b"alternate-key"]),
    Some("default"),
  )
  assert_eq(
    reload_scope(previous, [b"leaf", b"key", b"alternate", b"new-key"]),
    Some("alternate"),
  )
  assert_eq(
    reload_scope(previous, [b"new", b"key", b"alternate", b"new-key"]),
    Some("both"),
  )
  assert_eq(reload_scope([b"leaf", b"key"], [b"new", b"key"]), Some("default"))
}
