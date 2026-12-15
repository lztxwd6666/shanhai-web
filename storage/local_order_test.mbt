///|
test "ordinary object names distinguish shortlex from lexical order" {
  assert_eq("report-a.txt".compare("report-z"), 1)
  assert_eq("report-a.txt".lexical_compare("report-z"), -1)
}

///|
async test "local top-level object listing is lexicographic after filtering" {
  let root = @fs.tmpdir(prefix="shanhai-storage-order-")
  let store = Local::new(root~)
  defer @fs.remove(root, recursive=true)
  for name in ["report-z", "report-b.md", "other.txt", "report-a.txt"] {
    Storage::put(store, name, b"report")
  }
  let listed = Storage::list(store, "report-")
  assert_eq(listed, ["report-a.txt", "report-b.md", "report-z"])
}
