///|
test "provider information reports selected client release without a server" {
  let expected = @env.get_env_var("SHANHAI_MYSQL_EXPECT_CLIENT_RELEASE")
  match provider_info() {
    Some(info) => {
      assert_eq(load_status(), 0)
      assert_true(!info.library.is_empty())
      assert_true(!info.release.is_empty())
      if expected is Some(release) {
        assert_eq(info.release, release)
      }
    }
    None => assert_eq(expected, None)
  }
}
