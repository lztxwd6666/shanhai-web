///|
/// Why a finite, explicitly checkpoint-confirmed SSE batch sequence ended.
#derive(Debug, Eq)
pub(all) enum SseBatchEnd {
  /// The configured response count was reached.
  ResponseLimit
  /// The completed response did not offer a fresh representable checkpoint.
  NoProgress
  /// The application did not confirm the proposed checkpoint.
  CheckpointDeclined
  /// The application confirmed a checkpoint and chose to stop, or confirmed a reset.
  ConfirmedStop
  /// The event callback stopped within a response.
  ConsumerStopped
  /// The per-response byte budget was reached without observed completion.
  ByteLimit
}

///|
/// A caller's decision for a fresh checkpoint after a complete response.
#derive(Debug, Eq)
pub(all) enum SseCheckpointDecision {
  ConfirmAndContinue
  ConfirmAndStop
  DeclineCheckpoint
}

///|
/// Outcome of a bounded SSE batch sequence. Cursor is the last caller-supplied
/// or application-confirmed ID, not the latest ID seen in delivered data.
pub(all) struct SseBatchResult {
  responses : Int32
  cursor : String?
  reason : SseBatchEnd
}

///|
/// Consume successive finite SSE responses on one fixed direct HTTP or
/// verified HTTPS URL. After each clean HTTP completion, offer only a fresh,
/// nonempty representable checkpoint to the caller. Confirmation means this
/// endpoint's exclusive checkpoint covers all accepted events; the caller
/// chooses to continue, stop with confirmation, or decline without advancing.
/// The decision is also requested for the final allowed response.
/// On a completed explicit empty ID, optional confirm_reset may durably
/// clear the saved cursor and return true. A confirmed reset always stops
/// with ConfirmedStop and no cursor. False declines and retains the cursor.
/// Without this callback, an empty ID remains NoProgress.
/// A bodyless HTTP/1.1 204 counts as a response and stops with NoProgress
/// and the last confirmed cursor, without opening another response.
/// This is not exactly-once delivery: the application owns that checkpoint
/// contract and durable state. No retries after faults, redirects, or
/// reconnects from a partial response. The total deadline includes callbacks;
/// max_bytes is per response. A transport/callback error raises ClientError,
/// and previously confirmed checkpoints should already have been persisted.
/// An explicit bearer token requires verified direct HTTPS and applies only
/// to requests in this bounded call, all on the original URL.
pub async fn Client::consume_sse_batches(
  self : Client,
  url : String,
  max_bytes~ : Int32,
  max_responses~ : Int32,
  total_timeout_ms~ : Int32,
  last_event_id? : String,
  bearer_token? : String,
  on_event~ : async (@sse.ReceivedEvent) -> Bool,
  confirm_checkpoint~ : async (String) -> SseCheckpointDecision,
  confirm_reset? : async () -> Bool,
) -> SseBatchResult raise ClientError {
  self.check_sse_limits(max_bytes)
  guard max_responses > 0 && max_responses <= 64 && total_timeout_ms > 0 else {
    raise Io("invalid SSE batch sequence limits")
  }
  @async.with_timeout(
    total_timeout_ms,
    async fn() {
      let mut cursor = last_event_id
      for index in 0..<max_responses {
        let responses = index + 1
        let server_stopped = Ref(false)
        let (end, observed) = self.consume_sse_exchange(
          url,
          max_bytes,
          cursor,
          on_event,
          server_stopped~,
          bearer_token?,
        )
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
        if observed is Some("") && confirm_reset is Some(clear) {
          if clear() {
            return { responses, cursor: None, reason: ConfirmedStop, }
          }
          return { responses, cursor, reason: CheckpointDeclined, }
        }
        guard next_sse_checkpoint(cursor, observed) is Some(next) else {
          return { responses, cursor, reason: NoProgress, }
        }
        match confirm_checkpoint(next) {
          DeclineCheckpoint =>
            return { responses, cursor, reason: CheckpointDeclined, }
          ConfirmAndStop =>
            return { responses, cursor: Some(next), reason: ConfirmedStop, }
          ConfirmAndContinue => cursor = Some(next)
        }
      }
      { responses: max_responses, cursor, reason: ResponseLimit, }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    _ => raise Io("SSE batch sequence failed")
  }
}

///|
fn next_sse_checkpoint(previous : String?, observed : String?) -> String? {
  guard observed is Some(value) &&
    observed != previous &&
    !value.is_empty() &&
    @http.valid_field_value(value) &&
    !value.has_prefix(" ") &&
    !value.has_prefix("\t") &&
    !value.has_suffix(" ") &&
    !value.has_suffix("\t") else {
    return None
  }
  Some(value)
}

///|
test "batch checkpoint only advances with fresh representable IDs" {
  assert_eq(next_sse_checkpoint(Some("saved"), None), None)
  assert_eq(next_sse_checkpoint(Some("saved"), Some("saved")), None)
  assert_eq(next_sse_checkpoint(Some("saved"), Some("")), None)
  assert_eq(next_sse_checkpoint(Some("saved"), Some("next ")), None)
  assert_eq(
    next_sse_checkpoint(Some("saved"), Some("書架-é")),
    Some("書架-é"),
  )
}
