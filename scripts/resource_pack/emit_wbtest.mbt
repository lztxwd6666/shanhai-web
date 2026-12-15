///|
test "validate_rel_path accepts normal relative paths" {
  assert_true(validate_rel_path("assets"))
  assert_true(validate_rel_path("a/b/c.txt"))
  assert_true(validate_rel_path("space dir/s.txt"))
  assert_true(validate_rel_path("_x/.y"))
}

///|
test "validate_rel_path rejects absolute, empty, and dot segments" {
  assert_false(validate_rel_path(""))
  assert_false(validate_rel_path("/etc"))
  assert_false(validate_rel_path("../x"))
  assert_false(validate_rel_path("a/../b"))
  assert_false(validate_rel_path("a/./b"))
  assert_false(validate_rel_path("a//b"))
  assert_false(validate_rel_path("a\\b"))
  assert_false(validate_rel_path("a\u{0}b"))
}

///|
test "split_chunks keeps every byte and the chunk size" {
  let content = Bytes::make(33000, b'x')
  let chunks = split_chunks(content, 16000)
  assert_eq(chunks.length(), 3)
  assert_eq(chunks[0].length(), 16000)
  assert_eq(chunks[1].length(), 16000)
  assert_eq(chunks[2].length(), 1000)
  assert_eq(split_chunks(b"", 16000).length(), 0)
  assert_eq(split_chunks(b"ab", 16000).length(), 1)
}

///|
test "quote escapes what a literal cannot carry" {
  assert_eq(quote("a"), "\"a\"")
  assert_eq(quote("a\"b"), "\"a\\\"b\"")
  assert_eq(quote("a\\b"), "\"a\\\\b\"")
  assert_eq(quote("a\nb"), "\"a\\nb\"")
  assert_eq(quote("a\tb"), "\"a\\tb\"")
  assert_eq(quote("\u{1}"), "\"\\u{1}\"")
}

///|
test "entry_source emits the fixed shape" {
  let text = entry_source(0, "a.txt", "text/plain", b"\x00\x01")
  assert_true(text.contains("///|\nlet content_0000 : Bytes = {\n"))
  assert_true(text.contains("  let part_000 = b\"\\x00\\x01\"\n"))
  assert_true(text.contains("  buf.write_bytesview(part_000)\n"))
  assert_true(
    text.contains(
      "///|\nlet asset_0000 : @resource.Entry = @resource.Entry::new(\n  \"a.txt\", \"text/plain\", content_0000,\n)\n",
    ),
  )
}

///|
test "entry_source emits no part for an empty file" {
  let text = entry_source(7, "empty", "application/octet-stream", b"")
  assert_false(text.contains("let part_"))
  assert_true(text.contains("///|\nlet content_0007 : Bytes = {\n  let buf"))
}

///|
test "entry_source splits a large file into chunks" {
  let text = entry_source(
    0,
    "big.bin",
    "application/octet-stream",
    Bytes::make(16001, b'\x00'),
  )
  assert_true(text.contains("part_000"))
  assert_true(text.contains("part_001"))
  assert_true(text.contains("write_bytesview(part_001)"))
}

///|
test "aggregate_source puts seven references on a line" {
  let text = aggregate_source(9)
  assert_true(
    text.contains("pub let assets : @resource.Pack = @resource.Pack::new([\n"),
  )
  assert_true(
    text.contains(
      "  asset_0000, asset_0001, asset_0002, asset_0003, asset_0004, asset_0005, asset_0006,\n",
    ),
  )
  assert_true(text.contains("  asset_0007, asset_0008,\n"))
  assert_true(text.contains("])\n"))
  assert_eq(
    aggregate_source(0),
    "///|\npub let assets : @resource.Pack = @resource.Pack::new([\n])\n",
  )
}

///|
test "generated names are recognised exactly" {
  assert_true(is_generated_name("generated.mbt"))
  assert_true(is_generated_name("generated_00.mbt"))
  assert_true(is_generated_name("generated_99.mbt"))
  assert_false(is_generated_name("generated_0.mbt"))
  assert_false(is_generated_name("generated_000.mbt"))
  assert_false(is_generated_name("generated_x.mbt"))
  assert_false(is_generated_name("generated_extra.mbt"))
  assert_false(is_generated_name("main.mbt"))
}

///|
test "split_blocks keeps files under the cap" {
  let line = "x".repeat(100) + "\n"
  let blocks = []
  for _ in 0..<10 {
    blocks.push(line.repeat(300))
  }
  let files = split_blocks(blocks)
  assert_true(files.length() >= 5)
  for body in files {
    assert_true(count_lines(body) <= max_file_lines + 1)
  }
  // One blank separator line between two blocks in the same file.
  let joined = files.join("")
  assert_eq(count_lines(joined), 10 * 300 + (10 - files.length()))
}

///|
test "generated entries are numbered by full relative path" {
  // A depth-first walk of a/ and a.css visits a/note.txt first.
  let blocks = asset_blocks([
    { path: "a/note.txt", content_type: "text/plain", content: b"hello", },
    { path: "a.css", content_type: "text/css", content: b"body {}", },
  ])
  assert_true(blocks[0].contains("\"a.css\", \"text/css\", content_0000"))
  assert_true(
    blocks[1].contains("\"a/note.txt\", \"text/plain\", content_0001"),
  )
}

///|
test "pack arguments require explicit opt-in to allow empty sources" {
  assert_eq(
    pack_arguments(["assets", "output"]),
    Some(("assets", "output", false)),
  )
  assert_eq(
    pack_arguments(["--allow-empty", "assets", "output"]),
    Some(("assets", "output", true)),
  )
}

///|
async test "empty pack writer creates only fresh output and refuses occupied output" {
  let fresh = @fs.tmpdir(prefix="shanhai-empty-pack-fresh-")
  defer @fs.remove(fresh, recursive=true)
  write_empty_pack(fresh)
  assert_eq(@fs.readdir(fresh), ["generated.mbt"])
  assert_eq(
    @fs.read_text(fresh + "/generated.mbt"),
    generated_header + "\n" + aggregate_source(0),
  )

  let occupied = @fs.tmpdir(prefix="shanhai-empty-pack-occupied-")
  defer @fs.remove(occupied, recursive=true)
  let manual = occupied + "/manual.mbt"
  let authored = "// authored by hand\n"
  @fs.write_text(manual, authored)
  let refusal = try {
    write_empty_pack(occupied)
    None
  } catch {
    PackInput(message) => Some(message)
  }
  assert_eq(refusal, Some("--allow-empty requires an empty output directory"))
  assert_eq(@fs.readdir(occupied), ["manual.mbt"])
  assert_eq(@fs.read_text(manual), authored)
}
