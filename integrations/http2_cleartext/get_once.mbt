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
  let mut transport : &@server.Transport? = None
  let mut connect_error : @server.TcpConnectError? = None
  defer (if transport is Some(channel) { channel.close() })
  @client.http2_get_once(
    origin,
    write=async fn(bytes) {
      let channel = match transport {
        Some(already) => already
        None => {
          let connected = @server.TcpTransport::connect_numeric(
            peer,
            timeout_ms~,
          ) catch {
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
    },
    read=async fn(limit) {
      match transport {
        Some(channel) => channel.read_some(max_len=limit)
        None => None
      }
    },
    max_body_bytes~,
    timeout_ms~,
  ) catch {
    @client.Http2GetOnceError::Timeout as err => raise Exchange(err)
    err =>
      match connect_error {
        Some(failed) => raise Connect(failed)
        None => raise Exchange(err)
      }
  }
}
