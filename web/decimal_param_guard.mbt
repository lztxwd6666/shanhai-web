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

///|
/// Validate the guard's parameter against a route declaration before attaching
/// it. Supply the same complete pattern as the route, including any group
/// prefix. Returns None unless the name identifies exactly one single-segment
/// capture, constrained or unconstrained; invalid pattern syntax is reported
/// by the router compiler.
/// The returned guard still affects dispatch only, not reverse routing.
pub fn DecimalParamGuard::for_pattern(
  pattern : String,
  parameter : String,
) -> DecimalParamGuard? raise @router.PatternError {
  let compiled = @router.Pattern::compile(pattern)
  let mut found = false
  for segment in compiled.segments() {
    match segment {
      @router.Segment::Dynamic(name) | @router.Segment::Constrained(name, _) if name ==
        parameter => {
        if found {
          return None
        }
        found = true
      }
      @router.Segment::CatchAll(name) if name == parameter => return None
      _ => ()
    }
  }
  if found {
    Some(DecimalParamGuard(parameter))
  } else {
    None
  }
}
