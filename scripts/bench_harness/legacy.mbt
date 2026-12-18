///|
/// A verbatim copy of the pre-change matcher, used only to measure the delta.
///
/// Kept in the benchmark harness (not the library) so the shipping code has no
/// dead path. The body is the original `Pattern::match_path` from before the
/// offset-walking rewrite.
pub fn legacy_match_path(
  pattern : @router.Pattern,
  path : StringView,
  decode : (String) -> String?,
) -> Array[(String, String)]? {
  if !path.has_prefix("/") {
    return None
  }
  let rest = path[1:]
  let parts = rest.split("/").collect()
  let params = []
  let mut path_index = 0
  for seg in pattern.segments() {
    match seg {
      @router.Static(literal) => {
        let actual = match parts.get(path_index) {
          Some(v) => v
          None => return None
        }
        if actual != literal {
          return None
        }
        path_index = path_index + 1
      }
      @router.Dynamic(name) => {
        let actual = match parts.get(path_index) {
          Some(v) => v
          None => return None
        }
        if actual.length() == 0 {
          return None
        }
        let decoded = match decode(actual.to_owned()) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
        path_index = path_index + 1
      }
      @router.Constrained(name, constraint) => {
        let actual = match parts.get(path_index) {
          Some(v) => v
          None => return None
        }
        if actual.length() == 0 || !constraint.matches(actual) {
          return None
        }
        let decoded = match decode(actual.to_owned()) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
        path_index = path_index + 1
      }
      @router.CatchAll(name) => {
        let mut remainder = ""
        for i in path_index..<parts.length() {
          if i > path_index {
            remainder = remainder + "/"
          }
          remainder = remainder + parts[i].to_owned()
        }
        let decoded = match decode(remainder) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
        path_index = parts.length()
      }
    }
  }
  if path_index != parts.length() {
    return None
  }
  Some(params)
}
