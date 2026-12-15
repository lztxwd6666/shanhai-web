///|
test "OTLP keeps commas inside quoted metric label values" {
  let registry = Registry::new()
  let labels =
    #|region="Québec, Canada",role="worker"
  registry.inc("jobs_total", labels~)
  let expected =
    #|"attributes":[{"key":"region","value":{"stringValue":"Québec, Canada"}},{"key":"role","value":{"stringValue":"worker"}}]
  let body = encode_otlp(registry, service_name="test", now_unix_nano=1000L)
  assert_true(
    registry.render_prometheus().contains("jobs_total{" + labels + "} 1\n"),
  )
  assert_true(body.contains(expected), msg=body)
}

///|
test "OTLP decodes metric label escapes and quoted Unicode keys" {
  let registry = Registry::new()
  let labels =
    #|"作業名"="batch \"night\" at C:\\reports\n東京🚀", group = "east"
  registry.set("jobs_active", 1L, labels~)
  let expected =
    #|"attributes":[{"key":"作業名","value":{"stringValue":"batch \"night\" at C:\\reports\n東京🚀"}},{"key":"group","value":{"stringValue":"east"}}]
  let body = encode_otlp(registry, service_name="test", now_unix_nano=1000L)
  assert_true(
    registry.render_prometheus().contains("jobs_active{" + labels + "} 1\n"),
  )
  assert_true(body.contains(expected), msg=body)
}
