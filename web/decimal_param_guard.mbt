///|
/// A route guard that accepts a named path capture containing one or more
/// ASCII decimal digits. Leading zeroes are preserved, and no integer is
/// parsed. This guards dispatch only; reverse routing does not run guards.
pub(all) struct DecimalParamGuard(String)

///|
pub impl Guard for DecimalParamGuard with fn check(self, req) {
  guard req.param(self.0) is Some(value) && !value.is_empty() else {
    return false
  }
  for c in value {
    guard c is ('0'..<='9') else { return false }
  }
  true
}
