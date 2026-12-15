///|
/// Named test variables opt in to required live S3 checks. Never fall back to
/// the local fixture credentials for an explicitly configured endpoint.
fn s3_test_env(name : String) -> String raise Failure {
  guard @env.get_env_var(name) is Some(value) && !value.is_empty() else {
    fail("missing live S3 test setting: " + name)
  }
  value
}

///|
async fn live_s3() -> S3? {
  if @env.get_env_var("SHANHAI_S3_ENDPOINT") is Some(_) {
    return Some(
      S3::new(
        S3Config::minio(
          endpoint=s3_test_env("SHANHAI_S3_ENDPOINT"),
          bucket=s3_test_env("SHANHAI_S3_TEST_BUCKET"),
          access_key=s3_test_env("SHANHAI_S3_TEST_ACCESS_KEY"),
          secret_key=s3_test_env("SHANHAI_S3_TEST_SECRET_KEY"),
        ),
      ),
    )
  }
  // Retain the optional localhost fixture when no endpoint was configured.
  let _ = @http.get("http://127.0.0.1:9000/minio/health/live") catch {
    _ => return None
  }
  Some(
    S3::new(
      S3Config::minio(
        endpoint="http://127.0.0.1:9000",
        bucket="shanhai-test",
        access_key="minio-local-access",
        secret_key="minio-local-secret-change-me",
      ),
    ),
  )
}

///|
fn live_s3_key(suffix : String) -> String raise Failure {
  guard @util.random_token(12) is Some(id) else {
    fail("cannot allocate a unique live S3 test key")
  }
  "shanhai-live-test/" + id + "/" + suffix
}

///|
async fn verify_s3_round_trip(s3 : S3, key : String, payload : Bytes) -> Unit {
  S3::put(s3, key, payload, now=@util.now_amz())
  errdefer @async.protect_from_cancel(async fn() {
    S3::delete(s3, key, now=@util.now_amz()) catch {
      _ => ()
    }
  })
  let got = S3::get(s3, key, now=@util.now_amz())
  S3::delete(s3, key, now=@util.now_amz())
  assert_eq(got, Some(payload))
  assert_eq(S3::get(s3, key, now=@util.now_amz()), None)
}

///|
async test "put, get, delete against live S3" {
  guard live_s3() is Some(s3) else { return }
  verify_s3_round_trip(s3, live_s3_key("hello.txt"), b"hello from shanhai")
}

///|
async test "a key needing encoding round trips against live S3" {
  guard live_s3() is Some(s3) else { return }
  verify_s3_round_trip(
    s3,
    live_s3_key("a b+c%/d?e#f/café.txt"),
    b"encoded key",
  )
}
