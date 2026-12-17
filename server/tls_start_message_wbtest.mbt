///|
test "HTTPS startup distinguishes missing and incompatible OpenSSL" {
  assert_eq(tls_load_start_message(1), "OpenSSL is not available on this host")
  assert_eq(
    tls_load_start_message(2),
    "OpenSSL was found but is missing a required TLS adapter symbol",
  )
  assert_eq(
    tls_load_start_message(0),
    "cannot initialise the OpenSSL TLS provider",
  )
}
