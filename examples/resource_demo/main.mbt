///|
/// An embedded-asset service: three resources compiled into the binary and
/// served under `/assets`.
///
/// Run it: `moon run examples/resource_demo --target native`. It prints the
/// pack digest and listens on the framework's local default.
///
/// Verify that the generated pack matches the visible source files and bytes:
///
/// ```sh
/// moon run examples/resource_demo --target native -- verify
/// ```
async fn main {
  let assets : @resource.Pack = assets
  let argv = @env.args()
  if argv.length() == 2 && argv[1] == "verify" {
    verify(assets, "examples/resource_demo/assets") catch {
      err => {
        eprintln("verify failed: \{err}")
        @env.exit(1)
      }
    }
    println("verified \{assets.items().length()} assets")
    return
  }
  let app = @web.App::new()
  let app = app.get(
    "/assets/{path:*}",
    @resource.pack_handler(assets, prefix="/assets"),
  ) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  println("resource pack digest: \{assets.digest()}")
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8080),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}

///|
/// Verify the source inventory and the embedded inventory in both directions.
async fn verify(assets : @resource.Pack, root : String) -> Unit {
  if @fs.kind(root, follow_symlink=false) != @fs.FileKind::Directory {
    raise Failure("source is not a directory: \{root}")
  }
  let rebuilt = []
  verify_source_directory(assets, root, "", rebuilt)
  let disk_pack = @resource.Pack::new(rebuilt)
  for entry in assets.items() {
    if disk_pack.get(entry.path) is None {
      raise Failure("missing source asset: \{entry.path}")
    }
  }
  if disk_pack.digest() != assets.digest() {
    raise Failure("pack digest mismatch")
  }
}

///|
/// Start with the source tree so a file omitted from the pack cannot pass.
/// Like the generator, skip hidden names and only accept regular files.
async fn verify_source_directory(
  assets : @resource.Pack,
  dir : String,
  relative : String,
  rebuilt : Array[@resource.Entry],
) -> Unit {
  let names = @fs.readdir(
    dir,
    include_hidden=false,
    include_special=false,
    sort=true,
  )
  for name in names {
    let full = dir + "/" + name
    let path = if relative.is_empty() { name } else { relative + "/" + name }
    match @fs.kind(full, follow_symlink=false) {
      @fs.FileKind::Directory =>
        verify_source_directory(assets, full, path, rebuilt)
      @fs.FileKind::Regular => {
        guard assets.get(path) is Some(entry) else {
          raise Failure("unpacked source asset: \{path}")
        }
        let bytes = @fs.read_binary(full)
        if bytes != entry.content {
          raise Failure("content mismatch for \{path}")
        }
        rebuilt.push(@resource.Entry::new(path, entry.content_type, bytes))
      }
      _ => raise Failure("not a regular source asset: \{path}")
    }
  }
}
