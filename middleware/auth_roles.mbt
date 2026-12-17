///|
/// Authorize an authenticated identity if the application's membership
/// predicate accepts at least one configured role. Roles are snapshotted at
/// construction and checked in order until the first match. Missing identity
/// or an empty role list fails closed with 403. Install after authentication,
/// which remains responsible for 401. This layer does not resolve or store
/// memberships and does not read credentials or role headers.
pub fn authorize_any_role(
  roles~ : Array[String],
  has_role~ : (String, String) -> Bool,
  key~ : String = "identity",
) -> @web.Layer {
  let allowed = roles.copy()
  authorize_identity(key~, allow=name => {
    for role in allowed {
      if has_role(name, role) {
        return true
      }
    }
    false
  })
}
