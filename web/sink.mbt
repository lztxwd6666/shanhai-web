///|
/// A streaming body sink handed to handlers that produce data over time
/// (Server-Sent Events, chunked downloads).
///
/// It is a trait so the server can supply a chunked writer while tests supply
/// an in-memory collector.
pub(open) trait BodySink {
  async fn write(self : Self, data : Bytes) -> Unit
  async fn end(self : Self) -> Unit
}
