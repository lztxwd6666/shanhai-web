///|
/// Subscribe to one fixed, direct HTTP or verified HTTPS SSE URL. Reconnect
/// after clean HTTP 200 completion, even after a heartbeat-only response.
/// Send the last complete response's representable ID on the next GET;
/// no ID update keeps the cursor and an explicit empty ID clears it.
/// The server must implement resume. Events can repeat; this is not a
/// durable acknowledgement or exactly-once delivery.
///
/// At most max_responses (1..64) fresh connections are opened. Once per call,
/// a verified HTTP/2 peer that initially permits zero streams and drains with
/// NO_ERROR and last-stream-ID 0 before the GET may use the next connection
/// slot. No request was sent; it does not count as a response. A positive
/// reconnect_delay_ms (default 1000) is fixed unless max_reconnect_delay_ms
/// opts into server retry hints. Each clean response's last valid hint sets
/// the delay for subsequent GETs, bounded by that positive floor and ceiling.
/// The positive total deadline includes exchanges, callbacks and delays.
/// The per-response byte limit, a callback returning false, or a bodyless
/// 204 stops the call (NoProgress for 204). Partial response IDs never advance
/// the cursor. Direct trusted plaintext HTTP/1.1 also accepts a 200 with
/// neither length nor transfer coding, completed by TCP EOF. Plain EOF
/// cannot prove that the peer sent every intended byte; this is not a
/// durable checkpoint. Faults raise without redial; no redirect, proxy, cookie,
/// or downgrade. Bearer tokens require HTTPS.
pub async fn Client::subscribe_sse(
  self : Client,
  url : String,
  max_bytes~ : Int32,
  max_responses~ : Int32,
  total_timeout_ms~ : Int32,
  reconnect_delay_ms~ : Int32 = 1000,
  max_reconnect_delay_ms? : Int32,
  last_event_id? : String,
  bearer_token? : String,
  on_event~ : async (@sse.ReceivedEvent) -> Bool,
) -> SseBatchResult raise ClientError {
  guard reconnect_delay_ms > 0 &&
    !(max_reconnect_delay_ms is Some(ceiling) && ceiling < reconnect_delay_ms) else {
    raise Io("invalid SSE reconnect delay")
  }
  self.consume_sse_sequence(
    url,
    max_bytes,
    max_responses,
    total_timeout_ms,
    reconnect_delay_ms,
    subscription_cursor(last_event_id),
    bearer_token,
    on_event,
    max_reconnect_delay_ms?,
    replace_unopened_h2=true,
    allow_plain_eof=true,
    (cursor, observed) => {
      if observed is None {
        (cursor, None)
      } else {
        (subscription_cursor(observed), None)
      }
    },
  )
}

///|
fn subscription_cursor(cursor : String?) -> String? raise ClientError {
  guard cursor is Some(value) && !value.is_empty() else { return None }
  check_sse_resume_cursor(cursor)
  guard sse_cursor_fits_header_value(value) else {
    raise Io("SSE subscription cursor exceeds the header limit")
  }
  cursor
}

///|
/// after_complete runs only on a clean 200, including the final allowed one.
/// A nonempty stop reason returns with its accompanying cursor.
async fn Client::consume_sse_sequence(
  self : Client,
  url : String,
  max_bytes : Int32,
  max_responses : Int32,
  total_timeout_ms : Int32,
  reconnect_delay_ms : Int32,
  last_event_id : String?,
  bearer_token : String?,
  on_event : async (@sse.ReceivedEvent) -> Bool,
  after_complete : async (String?, String?) -> (String?, SseBatchEnd?),
  max_reconnect_delay_ms? : Int32,
  replace_unopened_h2~ : Bool = false,
  allow_plain_eof~ : Bool = false,
) -> SseBatchResult raise ClientError {
  self.check_sse_limits(max_bytes)
  guard max_responses > 0 && max_responses <= 64 && total_timeout_ms > 0 else {
    raise Io("invalid SSE batch sequence limits")
  }
  @async.with_timeout(
    total_timeout_ms,
    async fn() {
      let mut cursor = last_event_id
      let mut delay = reconnect_delay_ms
      let on_retry_ms : ((Int32) -> Unit)? = match max_reconnect_delay_ms {
        Some(ceiling) =>
          Some(ms => delay = ms.max(reconnect_delay_ms).min(ceiling))
        None => None
      }
      let mut may_replace = replace_unopened_h2
      let mut responses = 0
      for attempt in 0..<max_responses {
        if attempt > 0 && delay > 0 {
          @async.sleep(delay)
        }
        let server_stopped = Ref(false)
        let exchange = self.consume_sse_exchange(
          url,
          max_bytes,
          cursor,
          on_event,
          server_stopped~,
          on_retry_ms?,
          bearer_token?,
          allow_plain_eof~,
          replace_unopened_h2=may_replace && attempt + 1 < max_responses,
        )
        let (end, observed) = match exchange {
          UnopenedH2 => {
            may_replace = false
            continue
          }
          Served(result) => result
        }
        responses += 1
        if server_stopped.val {
          return { responses, cursor, reason: NoProgress, }
        }
        match end {
          @sse.StoppedByConsumer =>
            return { responses, cursor, reason: ConsumerStopped, }
          @sse.ByteLimitReached =>
            return { responses, cursor, reason: ByteLimit, }
          @sse.EndOfInput => ()
        }
        let (updated, stop) = after_complete(cursor, observed)
        cursor = updated
        if stop is Some(reason) {
          return { responses, cursor, reason, }
        }
      }
      { responses, cursor, reason: ResponseLimit, }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise Io("SSE batch sequence failed")
    }
  }
}
