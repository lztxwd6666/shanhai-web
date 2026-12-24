///|
/// Read one operator-selected, nonsecret UTF-8 JSON listener profile and
/// overlay it on `base`. Only regular files of at most 8192 bytes are accepted;
/// the path and file content never appear in diagnostics. The path and its
/// directories must be controlled by the application/operator. This is not
/// a file sandbox. No file is discovered and no environment variable is read.
pub async fn Config::from_json_file(
  path : String,
  base~ : Config,
) -> Config raise StartError {
  guard !path.is_empty() && !path.contains("\u{0}") else {
    raise StartError("invalid listener profile path")
  }
  let kind = @fs.kind(path) catch {
    _ => raise StartError("cannot read listener profile")
  }
  guard kind is @fs.Regular else {
    raise StartError("listener profile must be a regular file")
  }
  let file = @fs.open(path, mode=ReadOnly) catch {
    _ => raise StartError("cannot open listener profile")
  }
  defer file.close()
  guard file.kind() is @fs.Regular else {
    raise StartError("listener profile must be a regular file")
  }
  let data = FixedArray::make(8193, b'\x00')
  let mut n = 0
  while n < data.length() {
    let count = file.read_into(data.mut_view(start=n)) catch {
      _ => raise StartError("cannot read listener profile")
    }
    if count == 0 {
      break
    }
    n = n + count
  }
  if n > 8192 {
    raise StartError("listener profile exceeds 8192 bytes")
  }
  let text = @utf8.decode(Bytes::from_array(data)[:n]) catch {
    _ => raise StartError("listener profile is not UTF-8")
  }
  Config::from_json(text, base~)
}
