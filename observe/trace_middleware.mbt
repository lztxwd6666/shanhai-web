///|
/// The server-span middleware.
///
/// For every dispatched request it resolves the incoming context (a single
/// `traceparent` header, parsed strictly), starts a server span under it or as a
/// new root, and writes the current span back to
/// `extensions["traceparent"]` for handlers and inner middleware. A valid
/// inbound `tracestate` is carried as one comma-joined list in
/// `extensions["tracestate"]`; without a valid inbound context it is removed so
/// an orphaned state cannot propagate.
///
/// The span name remains the request method. If routing supplied a registered
/// pattern, it is recorded as http.route. The concrete path is recorded
/// independently as url.path, and is never used as a fallback for http.route.
///
/// The span is recorded only when sampled; an unsampled request still gets a
/// fresh span id and propagates `-00`, so the trace chain stays connected.
/// Neither `extensions["request-id"]` nor the request headers are touched.
///
/// Wrap this layer outside the logger: `Trace::of_request` reads only
/// extensions, so a logger wrapped outside tracing sees `None` instead of a
/// wrong parent span.
pub fn tracing(buffer : SpanBuffer, sample_ratio~ : Double = 1.0) -> @web.Layer {
  @web.Layer::new("tracing", (req, next) => {
    let headers = req.inner().headers()
    let traceparents = headers.get_all("traceparent")
    // More than one traceparent is invalid per the W3C spec; do not pick one.
    let inbound : Trace? = if traceparents.length() == 1 {
      Trace::parse(traceparents[0])
    } else {
      None
    }
    let span = Span::start(
      req.verb().text(),
      parent?=inbound,
      sample_ratio~,
      kind=SpanKind::Server,
    )
    match span {
      Some(current) => {
        let context : Trace = {
          trace_id: current.trace_id,
          span_id: current.span_id,
          sampled: current.sampled,
        }
        req.extensions().set("traceparent", context.to_header())
        req.extensions().set(access_log_span_key, context.to_header())
      }
      None => {
        // With no local span, a valid inbound context still propagates.
        req.extensions().remove(access_log_span_key)
        match inbound {
          Some(parent) =>
            req.extensions().set("traceparent", parent.to_header())
          None => req.extensions().remove("traceparent")
        }
      }
    }
    match inbound {
      Some(_) => {
        let states = headers.get_all("tracestate")
        if states.length() > 0 {
          req.extensions().set("tracestate", states.join(","))
        } else {
          req.extensions().remove("tracestate")
        }
      }
      None => req.extensions().remove("tracestate")
    }
    // The canonical path is what routing saw; the raw target may carry
    // escapes that would split one resource across many attribute values.
    let method_text = req.verb().text()
    let path = req.path()
    let response = next.call_or_error(req)
    match span {
      // Unsampled spans only needed propagation before the handler.
      Some(current) if current.sampled => {
        let status = response.inner().status().code
        let span_status = if status >= 500 {
          SpanStatus::Failure
        } else {
          SpanStatus::Unset
        }
        let annotated = current
          .attribute(
            "http.request.method",
            AttributeValue::StringValue(method_text),
          )
          .attribute("url.path", AttributeValue::StringValue(path))
          .attribute(
            "http.response.status_code",
            AttributeValue::IntValue(status.to_int64()),
          )
        let annotated = match req.matched_route_pattern() {
          Some(pattern) =>
            annotated.attribute(
              "http.route",
              AttributeValue::StringValue(pattern),
            )
          None => annotated
        }
        buffer.push(annotated.finish(status=span_status))
      }
      _ => ()
    }
    response
  })
}
