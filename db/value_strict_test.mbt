///|
/// Strict value-conversion tests.

///|
test "as_int is strict about non-integral reals" {
  assert_eq(@db.Real(1.0).as_int(), Some(1L))
  assert_eq(@db.Real(-2.0).as_int(), Some(-2L))
  assert_eq(@db.Real(1.9).as_int(), None)
  assert_eq(@db.Real(0.0 / 0.0).as_int(), None)
  assert_eq(@db.Real(1.0 / 0.0).as_int(), None)
  // 2^63 is outside Int64's range even though it is integral.
  assert_eq(@db.Real(9223372036854775808.0).as_int(), None)
}

///|
test "as_bool understands driver representations" {
  assert_eq(@db.Integer(1L).as_bool(), Some(true))
  assert_eq(@db.Integer(0L).as_bool(), Some(false))
  assert_eq(@db.Text("t").as_bool(), Some(true))
  assert_eq(@db.Text("false").as_bool(), Some(false))
  assert_eq(@db.Text("yes").as_bool(), None)
  assert_eq(@db.Null.as_bool(), None)
}
