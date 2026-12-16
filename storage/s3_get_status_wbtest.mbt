///|
test "S3 whole-object GET does not accept a partial response" {
  assert_true(accept_s3_get_status("notes.txt", 200))
  assert_false(accept_s3_get_status("notes.txt", 404))
  let refused = try accept_s3_get_status("notes.txt", 206) catch {
    StorageError::Refused(message) => message == "GET notes.txt -> 206"
    err => raise err
  } noraise {
    _ => false
  }
  assert_true(refused)
}
