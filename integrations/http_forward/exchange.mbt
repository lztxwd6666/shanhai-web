///|
/// Run one plain HTTP forward exchange on an acquired server transport.
/// `acquire` receives only the configured proxy authority, after validating
/// the request. Its time is part of the same cooperative exchange deadline.
/// After returning a channel it transfers ownership here: it will be closed
/// once even if writing, reading or the deadline fails. `acquire` remains
/// responsible for any resource it never returns.
pub async fn exchange_owned(
  proxy : @client.HttpForwardProxy,
  read_verb : @client.HttpForwardReadMethod,
  destination : StringView,
  acquire~ : async (String) -> &@server.Transport,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @client.HttpForwardExchangeResult raise @client.HttpForwardExchangeError {
  let mut owned : &@server.Transport? = None
  defer (if owned is Some(channel) { channel.close() })
  proxy.exchange_once(
    read_verb,
    destination,
    write=async fn(route, request) {
      let channel = acquire(route.proxy_authority)
      owned = Some(channel)
      // Acquisition can finish cleanup and still hand over a channel on
      // cancellation. Own it before checking, and never write in that case.
      if @async.is_being_cancelled() {
        @async.pause()
      }
      channel.write_all(request)
    },
    read=async fn(limit) {
      match owned {
        Some(channel) => channel.read_some(max_len=limit)
        None => None
      }
    },
    max_body_bytes~,
    timeout_ms~,
  )
}
