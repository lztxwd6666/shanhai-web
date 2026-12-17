///|
async test "composed mandatory identity policies preserve the first non-allow" {
  let calls : Array[String] = []
  let policies : Array[async (String) -> IdentityAuthorization] = [
    name => {
      calls.push("membership")
      if name == "reader" {
        Deny
      } else {
        Allow
      }
    },
    name => {
      calls.push("availability")
      if name == "backup" {
        Unavailable
      } else {
        Allow
      }
    },
    _ => {
      calls.push("workspace")
      Allow
    },
  ]
  let policy = all_identity_policies(policies)
  policies.clear()
  assert_true(policy("reader") is Deny)
  assert_eq(calls, ["membership"])
  calls.clear()
  assert_true(policy("backup") is Unavailable)
  assert_eq(calls, ["membership", "availability"])
  calls.clear()
  assert_true(policy("editor") is Allow)
  assert_eq(calls, ["membership", "availability", "workspace"])
  assert_true(all_identity_policies([])("editor") is Deny)
}
