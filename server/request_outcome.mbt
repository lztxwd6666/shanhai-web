///|
/// Maximum number of characters recorded for method/path in a request outcome.
const MAX_OUTCOME_TEXT_CHARS : Int32 = 256

///|
/// Maximum number of characters recorded for a peer address in an outcome.
const MAX_OUTCOME_PEER_CHARS : Int32 = 128

///|
/// Bound a string to a fixed number of characters and replace control
/// characters so an observer/log line cannot be split by peer-controlled text.
fn bounded_outcome_text(text : String, max_chars : Int32) -> String {
  let out = @buffer.Buffer()
  let mut count = 0
  for c in text {
    if count >= max_chars {
      break
    }
    if c.is_control() {
      out.write_char_utf8('?')
    } else {
      out.write_char_utf8(c)
    }
    count = count + 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn elapsed_outcome_ms(started : Int64) -> Int64 {
  let raw = @async.now() - started
  if raw < 0L {
    0L
  } else {
    raw
  }
}

///|
fn bounded_outcome_peer(peer : String?) -> String? {
  match peer {
    Some(value) => Some(bounded_outcome_text(value, MAX_OUTCOME_PEER_CHARS))
    None => None
  }
}

///|
/// Build one bounded request-outcome record.
fn make_request_outcome(
  started : Int64,
  verb_text : String,
  path : String,
  status : Int32,
  outcome : @web.RequestOutcomeKind,
  route_pattern : String?,
  peer : String?,
) -> @web.RequestOutcome {
  {
    verb: bounded_outcome_text(verb_text, MAX_OUTCOME_TEXT_CHARS),
    path: bounded_outcome_text(path, MAX_OUTCOME_TEXT_CHARS),
    status,
    duration_ms: elapsed_outcome_ms(started),
    outcome,
    route_pattern,
    peer: bounded_outcome_peer(peer),
  }
}

///|
/// Notify one configured observer, swallowing callback errors.
fn call_request_observer(
  observer : @web.RequestObserver,
  report : @web.RequestOutcome,
) -> Unit {
  observer(report) catch {
    _ => ()
  }
}

///|
/// Notify the configured observer exactly once for a completed response.
fn notify_request_outcome(
  config : Config,
  started : Int64,
  verb_text : String,
  path : String,
  status : Int32,
  outcome : @web.RequestOutcomeKind,
  route_pattern : String?,
  peer : String?,
) -> Unit {
  match config.request_observer {
    Some(observer) =>
      call_request_observer(
        observer,
        make_request_outcome(
          started, verb_text, path, status, outcome, route_pattern, peer,
        ),
      )
    None => ()
  }
}
