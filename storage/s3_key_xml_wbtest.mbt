///|
test "S3 list returns XML-decoded key text once in document order" {
  let response =
    #|<ListBucketResult>
    #|  <Contents><Key>reports/R&amp;D.txt</Key></Contents>
    #|  <Contents><Key>reports/&lt;draft&gt; &quot;Ada&apos;s&quot;.txt</Key></Contents>
    #|  <Contents><Key>reports/&amp;amp;.txt</Key></Contents>
    #|  <Contents><Key>reports/&#233;&#x1F4C4;.txt</Key></Contents>
    #|  <Contents><Key>reports/東京%20notes.txt</Key></Contents>
    #|</ListBucketResult>
  assert_eq(xml_keys(response), [
    "reports/R&D.txt", "reports/<draft> \"Ada's\".txt", "reports/&amp;.txt", "reports/é📄.txt",
    "reports/東京%20notes.txt",
  ])
}

///|
test "S3 list rejects an incomplete XML reference in key text" {
  let response = "<ListBucketResult><Contents><Key>reports/R&amp</Key></Contents></ListBucketResult>"
  let rejected = try xml_keys(response) catch {
    StorageError::Refused(message) => message == "ListObjectsV2: bad response"
    _ => false
  } noraise {
    _ => false
  }
  assert_true(rejected)
}
