///|
/// Build a wire-level access-log observer for
/// `server.Config::request_observer`.
///
/// Unlike the `logger` layer, this callback sees early pre-dispatch responses
/// (400/408/413/417/431) as well as dispatched requests. Early responses have
/// no request id, response size, or 5xx error detail because no `Request` or
/// middleware ran; those fields therefore have no representation here (use the
/// layer logger inside dispatch when they are required). The outcome method and
/// path are bounded and escaped before emission.
pub fn logger_observer(
  config~ : LoggerConfig = LoggerConfig::default(),
  emit~ : (String) -> Unit = fn(line) { println(line) },
) -> @web.RequestObserver {
  outcome => {
    if !config.enabled {
      return
    }
    let line = match config.format {
      Text => render_outcome_text(outcome)
      Json => render_outcome_json(outcome)
    }
    emit(line)
  }
}

///|
fn outcome_method_text(outcome : @web.RequestOutcome) -> StringView {
  if outcome.verb.length() == 0 {
    "-"
  } else {
    outcome.verb
  }
}

///|
fn outcome_path_text(outcome : @web.RequestOutcome) -> StringView {
  if outcome.path.length() == 0 {
    "-"
  } else {
    outcome.path
  }
}

///|
fn render_outcome_text(outcome : @web.RequestOutcome) -> String {
  let out = @buffer.Buffer()
  write_escaped(out, outcome_method_text(outcome))
  out.write_string_utf8(" ")
  write_escaped(out, outcome_path_text(outcome))
  out.write_string_utf8(" ")
  out.write_string_utf8(outcome.status.to_string())
  out.write_string_utf8(" ")
  out.write_string_utf8(outcome.duration_ms.to_string())
  out.write_string_utf8("ms outcome=")
  out.write_string_utf8(outcome.outcome.label())
  match outcome.route_pattern {
    Some(pattern) => {
      out.write_string_utf8(" route=")
      write_escaped(out, pattern)
    }
    None => ()
  }
  match outcome.peer {
    Some(peer) => {
      out.write_string_utf8(" peer=")
      write_escaped(out, peer)
    }
    None => ()
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn render_outcome_json(outcome : @web.RequestOutcome) -> String {
  let out = @buffer.Buffer()
  out.write_string_utf8("{\"method\":\"")
  write_escaped(out, outcome.verb)
  out.write_string_utf8("\",\"path\":\"")
  write_escaped(out, outcome.path)
  out.write_string_utf8("\",\"status\":")
  out.write_string_utf8(outcome.status.to_string())
  out.write_string_utf8(",\"duration_ms\":")
  out.write_string_utf8(outcome.duration_ms.to_string())
  out.write_string_utf8(",\"outcome\":\"")
  out.write_string_utf8(outcome.outcome.label())
  out.write_string_utf8("\"")
  match outcome.route_pattern {
    Some(pattern) => {
      out.write_string_utf8(",\"route_pattern\":\"")
      write_escaped(out, pattern)
      out.write_string_utf8("\"")
    }
    None => ()
  }
  match outcome.peer {
    Some(peer) => {
      out.write_string_utf8(",\"peer\":\"")
      write_escaped(out, peer)
      out.write_string_utf8("\"")
    }
    None => ()
  }
  out.write_string_utf8("}")
  @utf8.decode_lossy(out.to_bytes())
}
