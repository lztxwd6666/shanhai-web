///|
/// Compare canonical generator output without taking the writer path.
async fn check_pack(
  assets : Array[Asset],
  output : String,
) -> Unit raise PackInput {
  let dir = @fs.opendir(output) catch {
    _ => raise PackInput("cannot open \{output}")
  }
  defer dir.close()
  let names = dir.read_all() catch {
    _ => raise PackInput("cannot list \{output}")
  }
  let expected_names = ["generated.mbt"]
  check_generated_file(
    dir,
    output,
    names,
    "generated.mbt",
    aggregate_source(assets.length()),
  )
  for index, body in split_blocks(asset_blocks(assets)) {
    let name = "generated_" + pad(index, 2) + ".mbt"
    expected_names.push(name)
    check_generated_file(dir, output, names, name, body)
  }
  for name in names {
    if is_check_output_name(name) && !expected_names.contains(name) {
      raise PackInput("unexpected generated output: \{name}")
    }
  }
}

///|
/// The emitter can number shards above 99. This comparison rule is not an
/// ownership test and is never used by the writer's cleanup.
fn is_check_output_name(name : StringView) -> Bool {
  if is_generated_name(name) {
    return true
  }
  guard name.has_prefix("generated_") && name.has_suffix(".mbt") else {
    return false
  }
  let digits = name[10:name.length() - 4]
  guard digits.length() > 2 && !digits.has_prefix("0") else { return false }
  for digit in digits {
    if !is_digit(digit) {
      return false
    }
  }
  true
}

///|
async fn check_generated_file(
  dir : @fs.Directory,
  output : String,
  names : Array[String],
  name : String,
  body : String,
) -> Unit raise PackInput {
  if !names.contains(name) {
    raise PackInput("missing generated output: \{name}")
  }
  let kind = @fs.kind(output + "/" + name, follow_symlink=false) catch {
    _ => raise PackInput("cannot inspect generated output: \{name}")
  }
  if kind != @fs.FileKind::Regular {
    raise PackInput("not a regular generated output: \{name}")
  }
  let file = dir.open(name, mode=ReadOnly) catch {
    _ => raise PackInput("cannot open generated output: \{name}")
  }
  defer file.close()
  let expected = @utf8.encode(generated_header + "\n" + body)
  let size = file.size() catch {
    _ => raise PackInput("cannot size generated output: \{name}")
  }
  if size != expected.length().to_int64() {
    raise PackInput("out-of-date generated output: \{name}")
  }
  let actual = file.read_exactly(expected.length()) catch {
    _ => raise PackInput("cannot read generated output: \{name}")
  }
  if actual != expected {
    raise PackInput("out-of-date generated output: \{name}")
  }
}
