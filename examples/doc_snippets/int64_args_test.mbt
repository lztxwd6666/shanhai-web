///|
fn quota_error(requested~ : Int64, limit~ : Int64) -> @validation.Violation? {
  if requested <= limit {
    return None
  }
  Some(@validation.Violation::{
    path: ["quota"],
    code: "cross_field",
    args: {
      "limit": @validation.int64_arg(limit),
      "requested": @validation.int64_arg(requested),
    },
  })
}

///|
test "a custom quota error preserves exact integer argument types" {
  assert_true(quota_error(requested=10L, limit=10L) is None)
  let error = quota_error(requested=9007199254740993L, limit=10L).unwrap()
  assert_eq(
    @validation.errors_to_json([error]).stringify(),
    "{\"schema_version\":1,\"errors\":[{\"path\":\"/quota\",\"code\":\"cross_field\",\"args\":{\"limit\":10,\"requested\":\"9007199254740993\"}}]}",
  )
}
