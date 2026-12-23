///|
/// A verified opening response with the already-read bytes after its head.
pub struct ClientOpeningExchange {
  head : @http.ResponseHead
  unread : Bytes
}

///|
/// An opening exchange stopped without upgrading or retrying.
#derive(Debug)
pub(all) suberror ClientOpeningExchangeError {
  InvalidDeadline
  Build(ClientOpeningError)
  Timeout
  IoFailed
  UnexpectedEof
  InvalidReadSize
  HeadLimit
  Parse(@http.ParseError)
  Handshake(ClientHandshakeError)
}

///|
/// Send one extension-free opening request over caller-owned byte callbacks.
/// `write` writes all supplied bytes; `read(limit)` returns 1..limit bytes
/// or None for EOF. The HTTP head uses the default parser limits and a
/// cooperative deadline covers I/O. The caller retains transport ownership
/// and must deliver the returned unread bytes before reading it again.
/// Only the first response head is considered; interim heads are unsupported.
/// No dial, redirect, retry, or frame exchange is performed.
pub async fn exchange_client_opening(
  authority~ : StringView,
  target~ : StringView,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  timeout_ms~ : Int32,
) -> ClientOpeningExchange raise ClientOpeningExchangeError {
  exchange_opening_mode(
    authority,
    target,
    write,
    read,
    timeout_ms,
    compressed=false,
  ).0
}

///|
async fn exchange_opening_mode(
  authority : StringView,
  target : StringView,
  write : async (Bytes) -> Unit,
  read : async (Int32) -> Bytes?,
  timeout_ms : Int32,
  compressed~ : Bool,
  protocols~ : Array[String] = [],
  authorization? : String,
) -> (ClientOpeningExchange, String?) raise ClientOpeningExchangeError {
  guard timeout_ms > 0 else { raise InvalidDeadline }
  let opening = build_opening_mode(
    authority,
    target,
    compressed~,
    protocols~,
    authorization?,
  ) catch {
    err => raise Build(err)
  }
  @async.with_timeout(
    timeout_ms,
    async fn() {
      write(opening.wire)
      receive_client_opening(opening.key, read, compressed~, protocols~)
    },
    error=ClientOpeningExchangeError::Timeout,
  ) catch {
    ClientOpeningExchangeError::_ as err => raise err
    _ => raise IoFailed
  }
}

///|
async fn receive_client_opening(
  key : String,
  read : async (Int32) -> Bytes?,
  compressed~ : Bool,
  protocols~ : Array[String],
) -> (ClientOpeningExchange, String?) {
  let pending = @buffer.Buffer()
  for ;; {
    let bytes = pending.to_bytes()
    let response = @http.parse_response_head(bytes[:]) catch {
      err => raise ClientOpeningExchangeError::Parse(err)
    }
    if response is Complete(head, used) {
      let selected = validate_opening_mode(head, key, protocols, compressed~) catch {
        err => raise ClientOpeningExchangeError::Handshake(err)
      }
      guard protocols.is_empty() || selected is Some(_) else {
        raise ClientOpeningExchangeError::Handshake(
          ClientHandshakeError::UnofferedSubprotocol,
        )
      }
      return ({ head, unread: bytes[used:].to_owned(), }, selected)
    }
    let remaining = @http.default_limits.head - pending.length()
    guard remaining > 0 else { raise ClientOpeningExchangeError::HeadLimit }
    // A callback backed by a buffer may not itself suspend.
    @async.pause()
    guard read(remaining) is Some(chunk) else {
      raise ClientOpeningExchangeError::UnexpectedEof
    }
    guard !chunk.is_empty() && chunk.length() <= remaining else {
      raise ClientOpeningExchangeError::InvalidReadSize
    }
    pending.write_bytesview(chunk)
  }
}
