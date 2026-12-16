///|
async test "ordinary duplicate local object deletes succeed" {
  let root = @fs.tmpdir(prefix="shanhai-local-delete-")
  defer @fs.remove(root, recursive=true)
  let store = Local::new(root~)
  Storage::put(store, "team/report.txt", b"report")
  Storage::put(store, "team/remaining.txt", b"keep")
  Storage::delete(store, "team/report.txt")
  @async.with_task_group(group => {
    let first = group.spawn(() => Storage::delete(store, "team/report.txt"))
    let second = group.spawn(() => Storage::delete(store, "team/report.txt"))
    first.wait()
    second.wait()
  })
  assert_eq(Storage::get(store, "team/report.txt"), None)
  assert_eq(Storage::get(store, "team/remaining.txt"), Some(b"keep"))
}

///|
async test "local delete does not hide a nonempty directory refusal" {
  let root = @fs.tmpdir(prefix="shanhai-local-delete-")
  defer @fs.remove(root, recursive=true)
  let store = Local::new(root~)
  Storage::put(store, "team/report.txt", b"report")
  let refused = try Storage::delete(store, "team") catch {
    StorageError::Refused(_) => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(refused)
  assert_eq(Storage::get(store, "team/report.txt"), Some(b"report"))
}
