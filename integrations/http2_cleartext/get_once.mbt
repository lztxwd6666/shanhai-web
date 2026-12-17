///|
/// Separate numeric connection failures from errors in the HTTP/2 exchange.
#derive(Debug)
pub(all) suberror Http2NumericGetError {
  Connect(@server.TcpConnectError)
  Exchange(@client.Http2GetOnceError)
}

///|
/// Open exactly one numeric TCP peer (including an explicit port), perform a
/// single cleartext prior-knowledge HTTP/2 GET, and close the transport.
/// `origin` controls the HTTP authority, not where the socket connects.
/// The cooperative deadline covers connection establishment and the request.
/// No DNS, TLS, protocol upgrade, fallback, or connection reuse is performed.
pub async fn get_once_numeric(
  origin : @client.Url,
  peer~ : StringView,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2NumericGetError {
  read_once_numeric(
    origin,
    peer~,
    max_body_bytes~,
    timeout_ms~,
    mode=DefaultGet,
  )
}

///|
/// Perform one HEAD on an explicitly selected numeric peer and close it.
/// Uses the same deadline, cleartext prior knowledge, and ownership contract
/// as get_once_numeric. Representation Content-Length is preserved.
pub async fn head_once_numeric(
  origin : @client.Url,
  peer~ : StringView,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2NumericGetError {
  read_once_numeric(origin, peer~, max_body_bytes=0, timeout_ms~, mode=HeadOnly)
}

///|
/// Perform one GET to an explicit numeric peer with opt-in 1 MiB receive
/// credit, then close the transport. The caller selects a body limit no
/// greater than 1 MiB. The default connector is unchanged.
pub async fn get_once_numeric_with_credit(
  origin : @client.Url,
  peer~ : StringView,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2NumericGetError {
  read_once_numeric(origin, peer~, max_body_bytes~, timeout_ms~, mode=CreditGet)
}

///|
priv enum NumericReadMode {
  DefaultGet
  HeadOnly
  CreditGet
}

///|
async fn read_once_numeric(
  origin : @client.Url,
  peer~ : StringView,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  mode~ : NumericReadMode,
) -> @http2.ClientBufferedResponse raise Http2NumericGetError {
  with_numeric_transport(peer, timeout_ms, async fn(write, read) {
    match mode {
      HeadOnly => @client.http2_head_once(origin, write~, read~, timeout_ms~)
      DefaultGet =>
        @client.http2_get_once(
          origin,
          write~,
          read~,
          max_body_bytes~,
          timeout_ms~,
        )
      CreditGet =>
        @client.http2_get_once_with_credit(
          origin,
          write~,
          read~,
          max_body_bytes~,
          timeout_ms~,
        )
    }
  })
}

///|
/// Perform one detailed GET to an explicitly selected numeric plaintext peer.
/// Trailers are returned separately. The receive window can be enlarged
/// without opting into DNS, TLS, reuse, fallback, or a separate connector.
pub async fn get_once_numeric_detailed(
  origin : @client.Url,
  peer~ : StringView,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  receive_window~ : @client.Http2ReceiveWindow = DefaultWindow,
) -> @http2.ClientBufferedResponseWithTrailers raise Http2NumericGetError {
  with_numeric_transport(peer, timeout_ms, async fn(write, read) {
    @client.http2_get_once_detailed(
      origin,
      write~,
      read~,
      max_body_bytes~,
      timeout_ms~,
      receive_window~,
    )
  })
}

///|
async fn[T] with_numeric_transport(
  peer : StringView,
  timeout_ms : Int32,
  exchange : async (async (Bytes) -> Unit, async (Int32) -> Bytes?) -> T,
) -> T raise Http2NumericGetError {
  let mut transport : &@server.Transport? = None
  let mut connect_error : @server.TcpConnectError? = None
  defer (if transport is Some(channel) { channel.close() })
  let write = async fn(bytes : Bytes) {
    let channel = match transport {
      Some(already) => already
      None => {
        let connected = @server.TcpTransport::connect_numeric(peer, timeout_ms~) catch {
          err => {
            connect_error = Some(err)
            raise Http2NumericGetError::Connect(err)
          }
        }
        let owned : &@server.Transport = connected
        transport = Some(owned)
        if @async.is_being_cancelled() {
          @async.pause()
        }
        owned
      }
    }
    channel.write_all(bytes)
  }
  let read = async fn(limit : Int32) {
    match transport {
      Some(channel) => channel.read_some(max_len=limit)
      None => None
    }
  }
  exchange(write, read) catch {
    @client.Http2GetOnceError::Timeout as err => raise Exchange(err)
    @client.Http2GetOnceError::_ as err =>
      match connect_error {
        Some(failed) => raise Connect(failed)
        None => raise Exchange(err)
      }
    _ => raise Exchange(@client.Http2GetOnceError::IoFailed)
  }
}
