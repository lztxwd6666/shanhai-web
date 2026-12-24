///|
/// Why a bounded SSE sequence ended. Checkpoint-specific reasons apply only
/// to caller-confirmed batches.
#derive(Debug, Eq)
pub(all) enum SseBatchEnd {
  /// The connection budget was used. A subscription can use one slot without
  /// a response if verified HTTP/2 admission ended before a GET was sent.
  ResponseLimit
  /// The server sent a terminal 204, or a confirmed batch had no fresh checkpoint.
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
/// Outcome of a bounded SSE sequence. For confirmed batches, cursor is the
/// supplied or application-confirmed ID. For a subscription it is the last
/// complete response's resume cursor, not an update from a partial response.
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
/// A bodyless HTTP 204 counts as a response and stops with NoProgress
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
  self.consume_sse_sequence(
    url,
    max_bytes,
    max_responses,
    total_timeout_ms,
    0,
    last_event_id,
    bearer_token,
    on_event,
    async fn(cursor, observed) {
      if observed is Some("") && confirm_reset is Some(clear) {
        if clear() {
          return (None, Some(ConfirmedStop))
        }
        return (cursor, Some(CheckpointDeclined))
      }
      guard next_sse_checkpoint(cursor, observed) is Some(next) else {
        return (cursor, Some(NoProgress))
      }
      match confirm_checkpoint(next) {
        DeclineCheckpoint => (cursor, Some(CheckpointDeclined))
        ConfirmAndStop => (Some(next), Some(ConfirmedStop))
        ConfirmAndContinue => (Some(next), None)
      }
    },
  )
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
