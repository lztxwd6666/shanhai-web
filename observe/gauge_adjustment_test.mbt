///|
test "signed gauge adjustment returns the new value for exactly one series" {
  let registry = Registry::new()
  let ready = "queue=\"ready\""
  let delayed = "queue=\"delayed\""
  registry.set("pending_jobs", 8L, labels=delayed)
  assert_eq(registry.add_gauge("pending_jobs", 3L, labels=ready), 3L)
  assert_eq(registry.add_gauge("pending_jobs", -5L, labels=ready), -2L)
  assert_eq(registry.add_gauge("pending_jobs", 2L, labels=ready), 0L)
  assert_eq(registry.gauge_value("pending_jobs", labels=delayed), 8L)
  assert_eq(registry.gauge_value("pending_jobs", labels=ready), 0L)
  assert_true(
    registry.render_prometheus().contains("pending_jobs{queue=\"ready\"} 0\n"),
  )
  assert_eq(registry.add_gauge("other_jobs", -4L), -4L)
  assert_eq(registry.gauge_value("other_jobs"), -4L)
}
