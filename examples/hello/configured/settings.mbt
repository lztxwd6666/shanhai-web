///|
/// The application, not the framework, chooses the file and precedence.
/// Reading at most 8193 bytes avoids trusting a size that can change.
async fn hello_listener_config() -> @server.Config {
  let defaults = @server.Config::new()
  let base = match @env.args() {
    [_] => defaults
    [_, "--config", path] => {
      let text = read_listener_profile(path)
      @server.Config::from_json(text, base=defaults) catch {
        error => raise Failure(error.to_string())
      }
    }
    _ => raise Failure("usage: configured [--config PATH]")
  }
  @server.Config::from_env(base~) catch {
    _ => raise Failure("invalid SHANHAI listener environment override")
  }
}

///|
async fn read_listener_profile(path : String) -> String {
  let kind = @fs.kind(path) catch {
    _ => raise Failure("cannot read listener profile")
  }
  guard kind is @fs.Regular else {
    raise Failure("listener profile must be a regular file")
  }
  let file = @fs.open(path, mode=ReadOnly) catch {
    _ => raise Failure("cannot open listener profile")
  }
  defer file.close()
  guard file.kind() is @fs.Regular else {
    raise Failure("listener profile must be a regular file")
  }
  let data = FixedArray::make(8193, b'\x00')
  let mut n = 0
  while n < data.length() {
    let count = file.read_into(data.mut_view(start=n)) catch {
      _ => raise Failure("cannot read listener profile")
    }
    if count == 0 {
      break
    }
    n = n + count
  }
  if n > 8192 {
    raise Failure("listener profile exceeds 8192 bytes")
  }
  @utf8.decode(Bytes::from_array(data)[:n]) catch {
    _ => raise Failure("listener profile is not UTF-8")
  }
}
