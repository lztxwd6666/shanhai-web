///|
/// Why a bounded SSE consumption call finished normally.
pub(all) enum ClientEventEnd {
  EndOfInput
  StoppedByConsumer
  ByteLimitReached
}

///|
/// The callback or byte budget did not meet the decoder adapter contract.
#derive(Debug, Eq)
pub(all) suberror ClientEventReadError {
  InvalidByteBudget
  InvalidChunkSize(limit~ : Int32, got~ : Int32)
}

///|
/// Decode events from caller-owned byte chunks and deliver them in order.
/// `read(limit)` must return 1..limit bytes or None for EOF.
/// `on_event` returns false to stop; later events from that chunk are not
/// delivered. A chunk is decoded before any of its events are delivered.
/// No further read is made after stopping or reaching max_bytes.
/// This is a one-shot adapter: its decoder is discarded on return, including
/// any unfinished event. The caller owns the channel, cancellation and
/// media-type verification; there is no network setup or retry. If a callback
/// handles cancellation for cleanup, cancellation still propagates before
/// another callback or a normal completion result.
pub async fn consume_client_events(
  read~ : async (Int32) -> Bytes?,
  on_event~ : async (ReceivedEvent) -> Bool,
  max_bytes~ : Int32,
  max_buffer_bytes~ : Int32 = 65536,
) -> ClientEventEnd {
  consume_client_events_with_cursor(
    read~,
    on_event~,
    max_bytes~,
    max_buffer_bytes~,
  ).0
}

///|
/// Consume one stream and report an ID update only after observed EOF.
/// `Some("")` clears the caller's previous cursor; `None` at EOF means
/// this stream completed no ID update. An ID line in an unfinished block is
/// not committed. An ID-only block does not invoke the event callback.
/// Supply initial_id when continuing the same logical stream: data-only
/// events inherit it until an ID field changes it. The seed is not itself
/// a committed update.
///
/// Callback stop and byte-budget exhaustion always return no cursor update;
/// they may leave predecoded events undelivered. The caller still owns the
/// channel and all reconnection decisions. At clean EOF, on_retry_ms, if
/// supplied, receives the last complete valid retry line once, including a
/// control-only line. No hint is reported for partial reads or invalid-only
/// input. Decimal values above Int32 range saturate at 2147483647 ms.
/// A cancelled read or event callback cannot publish a cursor or retry hint
/// merely by handling cancellation and returning normally.
pub async fn consume_client_events_with_cursor(
  read~ : async (Int32) -> Bytes?,
  on_event~ : async (ReceivedEvent) -> Bool,
  max_bytes~ : Int32,
  max_buffer_bytes~ : Int32 = 65536,
  initial_id~ : String = "",
  on_retry_ms? : (Int32) -> Unit,
) -> (ClientEventEnd, String?) {
  guard max_bytes >= 0 else { raise ClientEventReadError::InvalidByteBudget }
  let decoder = EventDecoder::new(max_buffer_bytes~)
  decoder.id = initial_id
  let mut retry_ms : Int32? = None
  if on_retry_ms is Some(_) {
    decoder.observe_retry = Some(ms => retry_ms = Some(ms))
  }
  let mut remaining = max_bytes
  while remaining > 0 {
    // A caller reading from a buffer may not otherwise suspend.
    @async.pause()
    let limit = if remaining < 8192 { remaining } else { 8192 }
    let next = read(limit)
    propagate_consumer_cancellation()
    guard next is Some(chunk) else {
      if on_retry_ms is Some(report) && retry_ms is Some(ms) {
        report(ms)
      }
      propagate_consumer_cancellation()
      return (EndOfInput, decoder.committed_id)
    }
    guard !chunk.is_empty() && chunk.length() <= limit else {
      raise ClientEventReadError::InvalidChunkSize(limit~, got=chunk.length())
    }
    remaining -= chunk.length()
    for event in decoder.feed(chunk[:]) {
      let keep_reading = on_event(event)
      propagate_consumer_cancellation()
      if !keep_reading {
        return (StoppedByConsumer, None)
      }
    }
  }
  propagate_consumer_cancellation()
  (ByteLimitReached, None)
}

///|
/// Callback cleanup may catch cancellation. Re-enter it before invoking
/// another callback or publishing a normal result. Healthy callbacks do not
/// incur an extra scheduler yield.
async fn propagate_consumer_cancellation() -> Unit noraise {
  if @async.is_being_cancelled() {
    @async.pause()
  }
}
