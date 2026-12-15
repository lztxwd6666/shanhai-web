///|
/// Arithmetic only: these cases never allocate the indicated sizes, access
/// a native handle or pass synthetic data to a client library.
extern "C" fn checked_quote_length(
  input_bytes : Int32,
  escaped_bytes : UInt64,
) -> Int32 = "sh_mysql_quoted_length"

///|
test "quoted lengths fit the escape buffer including both string delimiters" {
  assert_eq(checked_quote_length(0, 0UL), 2)
  assert_eq(checked_quote_length(1, 2UL), 4)
  assert_eq(checked_quote_length(4, 8UL), 10)
  assert_eq(checked_quote_length(4, 9UL), 0)
  assert_eq(checked_quote_length(0, 1UL), 0)
  assert_eq(checked_quote_length(-1, 0UL), 0)
}

///|
test "quote errors and unrepresentable lengths have no usable result" {
  assert_eq(checked_quote_length(1, 0xffffffffUL), 0)
  assert_eq(checked_quote_length(1, 0xffffffffffffffffUL), 0)
  assert_eq(checked_quote_length(1073741823, 2147483645UL), 2147483647)
  assert_eq(checked_quote_length(1073741823, 2147483646UL), 0)
}
