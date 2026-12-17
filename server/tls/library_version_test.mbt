///|
test "loaded TLS provider release is stable and nonempty when reported" {
  let release = @tls.library_version()
  assert_eq(@tls.library_version(), release)
  if release is Some(version) {
    assert_true(!version.is_empty())
  }
}
