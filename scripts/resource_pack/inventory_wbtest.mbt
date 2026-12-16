///|
async test "collect_assets applies both inventory limits across nested directories" {
  let root = @fs.tmpdir(prefix="shanhai-pack-inventory-")
  defer @fs.remove(root, recursive=true)
  @fs.mkdir(root + "/alpha/nested", recursive=true)
  @fs.mkdir(root + "/beta")
  @fs.write_text(root + "/beta/b.txt", "bbb")
  @fs.write_text(root + "/alpha/nested/a.txt", "aa")

  let at_limit = collect_assets(root, byte_limit=5L, entry_limit=2)
  let entries = at_limit.map(asset => (asset.path, asset.content))
  assert_eq(entries.length(), 2)
  assert_true(entries.contains(("alpha/nested/a.txt", b"aa")))
  assert_true(entries.contains(("beta/b.txt", b"bbb")))
  let bytes = try {
    ignore(collect_assets(root, byte_limit=4L, entry_limit=2))
    None
  } catch {
    PackInput(message) => Some(message)
  }
  let count = try {
    ignore(collect_assets(root, byte_limit=5L, entry_limit=1))
    None
  } catch {
    PackInput(message) => Some(message)
  }
  assert_eq(
    (bytes, count),
    (Some("the pack exceeds 4 bytes"), Some("more than 1 resources")),
  )
}
