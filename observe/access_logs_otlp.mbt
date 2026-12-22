///|
fn log_attr(key : String, field : String, value : String) -> Json {
  {
    "key": Json::string(key),
    "value": Json::object(Map([(field, Json::string(value))])),
  }
}

///|
fn encode_access_log(record : AccessLog) -> Json {
  let fields : Map[String, Json] = Map([
    ("timeUnixNano", Json::string(record.timestamp.to_string())),
    ("body", { "stringValue": "HTTP request dispatched" }),
    (
      "attributes",
      Json::array([
        log_attr("http.route", "stringValue", record.route),
        log_attr("http.request.method", "stringValue", record.verb),
        log_attr(
          "http.response.status_code",
          "intValue",
          record.status.to_string(),
        ),
        log_attr(
          "shanhai.dispatch.duration_ms",
          "intValue",
          record.duration_ms.to_string(),
        ),
      ]),
    ),
  ])
  if record.trace is Some(trace) {
    fields["traceId"] = Json::string(trace.trace_id)
    fields["spanId"] = Json::string(trace.span_id)
    fields["flags"] = Json::number(if trace.sampled { 1.0 } else { 0.0 })
  }
  Json::object(fields)
}

///|
fn encode_access_logs(
  records : Array[AccessLog],
  service_name : String,
) -> String {
  let root : Json = {
    "resourceLogs": [
      {
        "resource": resource_json(service_name),
        "scopeLogs": [
          {
            "scope": instrumentation_scope_json(),
            "logRecords": Json::array(records.map(encode_access_log)),
          },
        ],
      },
    ],
  }
  root.stringify()
}

///|
/// The collector's acknowledgment of one non-retried access-log batch.
pub(all) enum AccessLogExportOutcome {
  NoLogs
  Accepted
  PartialSuccess(rejected_log_records~ : Int64)
  UnrecognizedAcknowledgment
}

///|
/// Drain at most the configured max_points and send once to the complete
/// logs endpoint. Drained records are not requeued on any outcome.
pub async fn export_access_logs(
  buffer : AccessLogBuffer,
  config~ : ExporterConfig,
) -> AccessLogExportOutcome raise ExportError {
  let count = config.max_points.max(0).min(buffer.records.length())
  if count == 0 {
    return NoLogs
  }
  let batch = buffer.records[:count].to_owned()
  buffer.records = buffer.records[count:].to_owned()
  let payload = @utf8.encode(encode_access_logs(batch, config.service_name))
  let (status, acknowledgment) = post_bounded_access_logs(config, payload)
  match
    classify_otlp_acknowledgment(status, acknowledgment, "rejectedLogRecords") {
    Some((0L, None)) => Accepted
    Some((rejected_log_records, _)) => PartialSuccess(rejected_log_records~)
    None => UnrecognizedAcknowledgment
  }
}

///|
async fn post_bounded_access_logs(
  config : ExporterConfig,
  payload : Bytes,
) -> (Int32, Bytes) raise ExportError {
  @async.with_timeout(5000, async fn() {
    let (status, acknowledgment) = post_bounded_otlp_response(
      config,
      payload,
      own_headers=true,
    )
    guard acknowledgment is Some(bytes) else {
      raise ExportError::Transport(
        "access log acknowledgment exceeds 4096 bytes",
      )
    }
    (status, bytes)
  }) catch {
    ExportError::_ as error => raise error
    _ => raise ExportError::Transport("access log export did not finish")
  }
}
