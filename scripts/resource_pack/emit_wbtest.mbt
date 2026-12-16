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
test "pack output must be outside the source inventory" {
  assert_eq(pack_path_error("assets", "assets-built"), None)
  assert_eq(pack_path_error("demo/assets", "demo"), None)
  assert_true(pack_path_error("assets", "assets") is Some(_))
  assert_true(pack_path_error("assets", "assets/compiled") is Some(_))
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
    assert_true(count_lines(body) <= max_file_lines)
  }
  // One blank separator line between two blocks in the same file.
  let joined = files.join("")
  assert_eq(count_lines(joined), 10 * 300 + (10 - files.length()))
}

///|
test "split_blocks includes its separator in the line cap" {
  let first = "a\n".repeat(max_file_lines / 2)
  let fits = "b\n".repeat(max_file_lines - max_file_lines / 2 - 1)
  let spills = fits + "b\n"
  let oversized = "c\n".repeat(max_file_lines + 1)
  assert_eq(split_blocks([first, fits]), [first + "\n" + fits])
  assert_eq(split_blocks([first, spills]), [first, spills])
  assert_eq(split_blocks([oversized, "b\n"]), [oversized, "b\n"])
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
test "pack arguments choose writing or explicit read-only checking" {
  assert_true(
    pack_arguments(["assets", "output"]) is Some(("assets", "output", Generate)),
  )
  assert_true(
    pack_arguments(["--allow-empty", "assets", "output"])
    is Some(("assets", "output", AllowEmpty)),
  )
  assert_true(
    pack_arguments(["--check", "assets", "output"])
    is Some(("assets", "output", Check)),
  )
}

///|
test "pack arguments reject combined options" {
  assert_true(
    pack_arguments(["--check", "--allow-empty", "assets", "output"]) is None,
  )
  assert_true(pack_arguments(["--allow-empty", "--check", "output"]) is None)
  assert_true(pack_arguments(["--check", "assets", "--allow-empty"]) is None)
  assert_true(pack_arguments(["--check", "assets"]) is None)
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

///|
async fn pack_check_error(assets : Array[Asset], output : String) -> String? {
  try {
    check_pack(assets, output)
    None
  } catch {
    PackInput(message) => Some(message)
  }
}

///|
async test "read-only pack check detects drift and leaves existing output intact" {
  let output = @fs.tmpdir(prefix="shanhai-pack-check-")
  defer @fs.remove(output, recursive=true)
  let assets = [
    { path: "note.txt", content_type: "text/plain", content: b"old note", },
  ]
  assert_eq(
    pack_check_error(assets, output),
    Some("missing generated output: generated.mbt"),
  )
  write_pack(assets, output)
  let shard = output + "/generated_00.mbt"
  let aggregate = output + "/generated.mbt"
  let shard_before = @fs.read_binary(shard)
  let aggregate_before = @fs.read_binary(aggregate)
  let manual = output + "/notes.mbt"
  @fs.write_text(manual, "// handwritten neighbor\n")
  assert_eq(pack_check_error(assets, output), None)
  let changed = [{ ..assets[0], content: b"new note", }]
  assert_eq(
    pack_check_error(changed, output),
    Some("out-of-date generated output: generated_00.mbt"),
  )
  let extra = output + "/generated_100.mbt"
  @fs.write_text(extra, "// ordinary extra file\n")
  assert_eq(
    pack_check_error(assets, output),
    Some("unexpected generated output: generated_100.mbt"),
  )
  assert_eq(@fs.read_binary(shard), shard_before)
  assert_eq(@fs.read_binary(aggregate), aggregate_before)
  assert_eq(@fs.read_text(extra), "// ordinary extra file\n")
  assert_eq(@fs.read_text(manual), "// handwritten neighbor\n")
}
