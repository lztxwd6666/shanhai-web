///|
/// Combine mandatory identity policies into one async decision callback.
/// The list is snapshotted and evaluated in order; the first Deny or
/// Unavailable is returned unchanged. An empty list denies by default.
/// Raised errors propagate normally and no later policy is evaluated.
pub fn all_identity_policies(
  policies : Array[async (String) -> IdentityAuthorization],
) -> async (String) -> IdentityAuthorization {
  let checks = policies.copy()
  async fn(name) {
    if checks.is_empty() {
      return Deny
    }
    for check in checks {
      match check(name) {
        Allow => ()
        Deny => return Deny
        Unavailable => return Unavailable
      }
    }
    Allow
  }
}
