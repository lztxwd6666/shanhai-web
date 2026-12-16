///|
/// Generate a resource pack module from a source directory.
///
/// Usage: `sh scripts/resource_pack.sh [--check | --allow-empty] <source-dir> <output-dir>`, both
/// repository-relative. The source directory is read recursively (hidden files
/// and directories are skipped), sorted by path, and emitted as
/// `generated_NN.mbt` files plus a `generated.mbt` aggregate exposing
/// `pub let assets : @resource.Pack`. Stale `generated*.mbt` files from an
/// earlier, larger set are deleted first. Any invalid input exits 1.
async fn main {
  let argv = @env.args()
  let (source, output, mode) = match pack_arguments(argv[1:]) {
    Some(arguments) => arguments
    None => {
      eprintln(
        "usage: resource_pack [--check | --allow-empty] <source-dir> <output-dir>",
      )
      @env.exit(1)
    }
  }
  if pack_path_error(source, output) is Some(message) {
    eprintln("resource_pack: " + message)
    @env.exit(1)
  }
  let source_kind = @fs.kind(source, follow_symlink=false) catch {
    _ => @fs.FileKind::Unknown
  }
  if source_kind != @fs.FileKind::Directory {
    eprintln("resource_pack: source is not a directory: \{source}")
    @env.exit(1)
  }
  let output_kind = @fs.kind(output, follow_symlink=false) catch {
    _ => @fs.FileKind::Unknown
  }
  if output_kind != @fs.FileKind::Directory {
    eprintln("resource_pack: output is not an existing directory: \{output}")
    @env.exit(1)
  }
  let assets = collect_assets(source) catch {
    PackInput(message) => {
      eprintln("resource_pack: " + message)
      @env.exit(1)
    }
  }
  if mode is Check {
    check_pack(assets, output) catch {
      PackInput(message) => {
        eprintln("resource_pack: " + message)
        @env.exit(1)
      }
    }
    println("resource_pack: verified \{assets.length()} assets in \{output}")
    return
  }
  if mode is AllowEmpty {
    if !assets.is_empty() {
      eprintln(
        "resource_pack: --allow-empty requires an empty source inventory",
      )
      @env.exit(1)
    }
    write_empty_pack(output) catch {
      PackInput(message) => {
        eprintln("resource_pack: " + message)
        @env.exit(1)
      }
    }
  } else {
    if assets.is_empty() {
      eprintln("resource_pack: the source directory contains no visible files")
      @env.exit(1)
    }
    write_pack(assets, output)
  }
  println("resource_pack: wrote \{assets.length()} assets to \{output}")
}

///|
fn pack_path_error(source : String, output : String) -> String? {
  if !validate_rel_path(source) || !validate_rel_path(output) {
    return Some(
      "both paths must be repository-relative and contain no empty, dot, or dot-dot segment, no backslash, and no NUL",
    )
  }
  if output == source || output.has_prefix(source + "/") {
    return Some("output must not be the source directory or nested inside it")
  }
  None
}

///|
priv enum PackMode {
  Generate
  AllowEmpty
  Check
}

///|
fn pack_arguments(args : ArrayView[String]) -> (String, String, PackMode)? {
  match args {
    [flag, source, output] if !pack_option(source) && !pack_option(output) =>
      match flag {
        "--check" => Some((source, output, Check))
        "--allow-empty" => Some((source, output, AllowEmpty))
        _ => None
      }
    [source, output] if !pack_option(source) && !pack_option(output) =>
      Some((source, output, Generate))
    _ => None
  }
}

///|
fn pack_option(value : String) -> Bool {
  value == "--check" || value == "--allow-empty"
}

///|
/// A generator error with a user-facing message.
priv suberror PackInput {
  PackInput(String)
}

///|
/// A single inventory shared by every directory in the asset tree.
priv struct Inventory {
  assets : Array[Asset]
  mut total : Int64
  byte_limit : Int64
  entry_limit : Int32
}

///|
/// Collect visible regular files under the source root with pack-wide limits.
async fn collect_assets(
  dir : String,
  byte_limit~ : Int64 = max_total_bytes,
  entry_limit~ : Int32 = max_entries,
) -> Array[Asset] raise PackInput {
  let inventory = Inventory::{ assets: [], total: 0L, byte_limit, entry_limit, }
  inventory.walk(dir, "")
  inventory.assets
}

///|
/// Visit one directory without resetting the entry or byte budget.
async fn Inventory::walk(
  self : Inventory,
  dir : String,
  relative : String,
) -> Unit raise PackInput {
  let names = @fs.readdir(
    dir,
    include_hidden=false,
    include_special=false,
    sort=false,
  ) catch {
    _ => raise PackInput("cannot read directory \{dir}")
  }
  names.mut_view().stable_sort_by(fn(a, b) { a.compare(b) })
  for name in names {
    let full = dir + "/" + name
    let rel = if relative.length() == 0 { name } else { relative + "/" + name }
    let kind = @fs.kind(full, follow_symlink=false) catch {
      _ => raise PackInput("cannot stat \{full}")
    }
    match kind {
      @fs.FileKind::SymLink => raise PackInput("refusing symbolic link \{full}")
      @fs.FileKind::Directory => self.walk(full, rel)
      @fs.FileKind::Regular => {
        if !validate_rel_path(rel) {
          raise PackInput("invalid resource path \{rel}")
        }
        let size = @fs.file_size(full) catch {
          _ => raise PackInput("cannot size \{full}")
        }
        if size > max_asset_bytes {
          raise PackInput(
            "resource " +
            rel +
            " is " +
            size.to_string() +
            " bytes; the per-resource limit is " +
            max_asset_bytes.to_string(),
          )
        }
        self.total += size
        if self.total > self.byte_limit {
          raise PackInput(
            "the pack exceeds " + self.byte_limit.to_string() + " bytes",
          )
        }
        if self.assets.length() >= self.entry_limit {
          raise PackInput(
            "more than " + self.entry_limit.to_string() + " resources",
          )
        }
        let content = @fs.read_binary(full) catch {
          _ => raise PackInput("cannot read \{full}")
        }
        self.assets.push({
          path: rel,
          content_type: @files.guess_type(rel),
          content,
        })
      }
      _ => raise PackInput("refusing special file \{full}")
    }
  }
}

///|
/// The opt-in only creates a new aggregate and never enters the cleanup path.
async fn write_empty_pack(output : String) -> Unit raise PackInput {
  let dir = @fs.opendir(output) catch {
    _ => raise PackInput("cannot open \{output}")
  }
  defer dir.close()
  let entries = dir.read_all(include_hidden=true) catch {
    _ => raise PackInput("cannot list \{output}")
  }
  if !entries.is_empty() {
    raise PackInput("--allow-empty requires an empty output directory")
  }
  // Exclusive creation cannot replace a file created after the listing.
  let file = dir.open("generated.mbt", mode=WriteOnly, create_mode=CreateNew) catch {
    _ => raise PackInput("cannot create generated.mbt")
  }
  defer file.close()
  file.write(@utf8.encode(generated_header + "\n" + aggregate_source(0))) catch {
    _ => raise PackInput("cannot write generated.mbt")
  }
}

///|
/// Remove stale generated files, then write the numbered files and aggregate.
async fn write_pack(assets : Array[Asset], output : String) -> Unit {
  let existing = @fs.readdir(
    output,
    include_hidden=false,
    include_special=false,
    sort=false,
  ) catch {
    _ => {
      eprintln("resource_pack: cannot list \{output}")
      @env.exit(1)
    }
  }
  for name in existing {
    if is_generated_name(name) {
      @fs.remove(output + "/" + name, allow_missing=true) catch {
        _ => {
          eprintln("resource_pack: cannot remove stale \{name}")
          @env.exit(1)
        }
      }
    }
  }
  // The aggregate file is regenerated last, so a failure mid-run never leaves
  // an aggregate that names a missing numbered file.
  let blocks = asset_blocks(assets)
  let files = split_blocks(blocks)
  for index, body in files {
    let name = "generated_" + pad(index, 2) + ".mbt"
    @fs.write_text(output + "/" + name, generated_header + "\n" + body) catch {
      _ => {
        eprintln("resource_pack: cannot write \{name}")
        @env.exit(1)
      }
    }
  }
  @fs.write_text(
    output + "/generated.mbt",
    generated_header + "\n" + aggregate_source(assets.length()),
  ) catch {
    _ => {
      eprintln("resource_pack: cannot write generated.mbt")
      @env.exit(1)
    }
  }
}

///|
fn asset_blocks(assets : Array[Asset]) -> Array[String] {
  let sorted = assets.copy()
  sorted.mut_view().stable_sort_by(fn(a, b) { a.path.compare(b.path) })
  let blocks = []
  for index, asset in sorted {
    blocks.push(
      entry_source(index, asset.path, asset.content_type, asset.content),
    )
  }
  blocks
}

///|
/// Pack whole entry blocks into as few files as the line cap allows. Blocks are
/// never split; a single block over the cap still gets its own file.
fn split_blocks(blocks : Array[String]) -> Array[String] {
  let files = []
  let mut current = @buffer.Buffer()
  let mut lines = 0
  for block in blocks {
    let block_lines = count_lines(block)
    if lines > 0 && lines + 1 + block_lines > max_file_lines {
      files.push(@utf8.decode_lossy(current.to_bytes()))
      current = @buffer.Buffer()
      lines = 0
    }
    if lines > 0 {
      current.write_string_utf8("\n")
      lines = lines + 1
    }
    current.write_string_utf8(block)
    lines = lines + block_lines
  }
  if lines > 0 {
    files.push(@utf8.decode_lossy(current.to_bytes()))
  }
  files
}
