///|
test "content digest matches the SHA-256 vectors" {
  assert_eq(
    Entry::new("a", "text/plain", b"abc").content_digest,
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    Entry::new("empty", "text/plain", b"").content_digest,
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}

///|
test "pack digest covers path, type, and content" {
  let base = Pack::new([Entry::new("a", "text/plain", b"abc")])
  let same_again = Pack::new([Entry::new("a", "text/plain", b"abc")])
  assert_eq(base.digest(), same_again.digest())
  let other_path = Pack::new([Entry::new("b", "text/plain", b"abc")])
  assert_true(base.digest() != other_path.digest())
  let other_type = Pack::new([Entry::new("a", "text/css", b"abc")])
  assert_true(base.digest() != other_type.digest())
  let other_content = Pack::new([Entry::new("a", "text/plain", b"abd")])
  assert_true(base.digest() != other_content.digest())
}

///|
test "pack digest is independent of entry order" {
  let forward = Pack::new([
    Entry::new("a", "text/plain", b"1"),
    Entry::new("b", "text/plain", b"2"),
  ])
  let backward = Pack::new([
    Entry::new("b", "text/plain", b"2"),
    Entry::new("a", "text/plain", b"1"),
  ])
  assert_eq(forward.digest(), backward.digest())
  assert_eq(forward.digest().length(), 64)
}
