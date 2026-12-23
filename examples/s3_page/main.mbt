///|
async fn main {
  guard @env.args() is [_, port] else { fail("expected owned fixture port") }
  let store = @storage.S3::new(
    @storage.S3Config::minio(
      endpoint="http://127.0.0.1:" + port,
      bucket="catalog",
      access_key="fixture-access",
      secret_key="fixture-secret",
    ),
  )
  @async.with_timeout(3000, () => {
    let now = "20261223T120000Z"
    let prefix = "exports/Café & "
    let first = store.list_page(prefix, now~)
    assert_eq(first.keys, ["exports/Café & Tea index.txt"])
    guard first.next_token is Some(token) else { fail("expected next page") }
    let second = store.list_page(prefix, continuation_token=token, now~)
    assert_eq(second.keys, ["exports/Café & Tea receipt.txt"])
    assert_eq(second.next_token, None)
    assert_eq(store.get(second.keys[0], now~), Some(b"receipt: published\n"))
  })
}
