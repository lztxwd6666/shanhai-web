///|
let verifier : String =
  #|import http.client
  #|import os
  #|import subprocess
  #|import sys
  #|from email import policy
  #|from email.parser import BytesParser
  #|
  #|expected = b"item,count\r\ncaf\xc3\xa9,2\r\ntea,3\r\n"
  #|path = "/static/Inventory.CSV"
  #|
  #|def http2_reply(verb, fields=()):
  #|    # The independent curl client must use h2, never an HTTP/1 fallback.
  #|    command = ["curl", "--disable", "--noproxy", "*",
  #|               "--http2-prior-knowledge", "--include",
  #|               "--silent", "--show-error", "--max-time", "2"]
  #|    if verb == "HEAD":
  #|        command.append("--head")
  #|    for field in fields:
  #|        command += ["--header", field]
  #|    command.append("http://" + sys.argv[1] + path)
  #|    raw = subprocess.run(command, check=True, capture_output=True, timeout=3).stdout
  #|    head, body = raw.split(b"\r\n\r\n", 1)
  #|    status, fields = head.split(b"\r\n", 1)
  #|    msg = BytesParser(policy=policy.default).parsebytes(fields + b"\r\n\r\n")
  #|    return status.split()[:2], msg, body
  #|
  #|if os.getenv("SHANHAI_FILES_H2_RANGE_UNIT") == "1":
  #|    status, head, body = http2_reply("HEAD")
  #|    assert (status, body) == ([b"HTTP/2", b"200"], b"")
  #|    assert head.get_all("Content-Length") == [str(len(expected))]
  #|    tag, = head.get_all("ETag")
  #|    for unit in ("bytes", "Bytes"):
  #|        status, reply, body = http2_reply(
  #|            "GET", [f"Range: {unit}=0-3", f"If-Range: {tag}"],
  #|        )
  #|        assert (status, body) == ([b"HTTP/2", b"206"], expected[:4]), (unit, status, body)
  #|        assert reply.get_all("Content-Range") == [f"bytes 0-3/{len(expected)}"]
  #|        assert reply.get_all("Content-Length") == ["4"]
  #|        assert reply.get_all("ETag") == [tag]
  #|        print(f"HTTP/2 {unit} range: 206, exact four bytes {body!r}")
  #|    sys.exit(0)
  #|
  #|conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|try:
  #|    conn.request("HEAD", path)
  #|    first_socket = conn.sock
  #|    assert first_socket is not None
  #|    with conn.getresponse() as head:
  #|        assert (head.version, head.status, head.read()) == (11, 200, b"")
  #|        assert head.headers.get_all("Content-Type") == ["text/csv"]
  #|        assert head.headers.get_all("Content-Length") == [str(len(expected))]
  #|        tag, = head.headers.get_all("ETag")
  #|        assert tag.startswith('"') and tag.endswith('"')
  #|    assert conn.sock is first_socket
  #|
  #|    conn.request("GET", path, headers={"Range": "bytes=0-3,12-16", "If-Range": tag})
  #|    with conn.getresponse() as reply:
  #|        assert (reply.version, reply.status) == (11, 206)
  #|        assert reply.headers.get_all("ETag") == [tag]
  #|        assert reply.getheader("Content-Range") is None
  #|        content_type, = reply.headers.get_all("Content-Type")
  #|        body = reply.read(4097)
  #|        assert len(body) <= 4096
  #|        assert reply.headers.get_all("Content-Length") == [str(len(body))]
  #|        assert reply.getheader("Transfer-Encoding") is None
  #|    envelope = b"Content-Type: " + content_type.encode("ascii") + b"\r\n\r\n"
  #|    multipart = BytesParser(policy=policy.default).parsebytes(envelope + body)
  #|    assert multipart.get_content_type() == "multipart/byteranges" and not multipart.defects
  #|    marker = b"--" + multipart.get_boundary().encode("ascii")
  #|    assert body.startswith(marker + b"\r\n") and body.endswith(b"\r\n" + marker + b"--\r\n")
  #|    assert body.count(b"\r\n" + marker + b"\r\n") == 1
  #|    first, second = multipart.iter_parts()
  #|    for part, start, end, exact in (
  #|        (first, 0, 3, b"item"), (second, 12, 16, b"caf\xc3\xa9"),
  #|    ):
  #|        assert not part.defects
  #|        assert part.get_all("Content-Type") == ["text/csv"]
  #|        assert part.get_all("Content-Range") == [f"bytes {start}-{end}/{len(expected)}"]
  #|        assert part.get_payload(decode=True) == exact
  #|    assert conn.sock is first_socket
  #|
  #|    plain = "/untagged/Inventory.CSV"
  #|    for verb in ("GET", "HEAD"):
  #|        conn.request(verb, plain, headers={"If-None-Match": "*"})
  #|        with conn.getresponse() as fresh:
  #|            assert fresh.status == 304, (verb, fresh.status)
  #|            assert fresh.read() == b"" and fresh.getheader("ETag") is None
  #|            assert fresh.getheader("Last-Modified") is not None
  #|        assert conn.sock is first_socket
  #|    conn.request("GET", plain, headers={"If-None-Match": '"v1"'})
  #|    with conn.getresponse() as untagged:
  #|        assert untagged.status == 200 and untagged.read() == expected
  #|        assert untagged.getheader("ETag") is None
  #|    conn.request("GET", "/untagged/missing.csv", headers={"If-None-Match": "*"})
  #|    with conn.getresponse() as missing:
  #|        assert missing.status == 404
  #|        missing.read()
  #|    assert conn.sock is first_socket
  #|
  #|    conn.request("GET", path)
  #|    with conn.getresponse() as full:
  #|        assert (full.version, full.status) == (11, 200)
  #|        assert full.headers.get_all("Content-Type") == ["text/csv"]
  #|        assert full.headers.get_all("ETag") == [tag]
  #|        assert full.headers.get_all("Content-Length") == [str(len(expected))]
  #|        assert full.read(len(expected) + 1) == expected
  #|    assert conn.sock is first_socket
  #|finally:
  #|    conn.close()
  #|print("verified CSV HEAD, two If-Range parts, untagged wildcard GET/HEAD and full GET on one HTTP/1.1 connection")

///|
async fn main {
  let root = @fs.tmpdir(prefix="shanhai-files-interop-")
  defer @fs.remove(root, recursive=true)
  @fs.write_binary(
    root + "/Inventory.CSV",
    b"item,count\r\ncaf\xc3\xa9,2\r\ntea,3\r\n",
  )
  // The two selected parts contain nine bytes altogether; the full file
  // exceeds this threshold and streams on the final GET.
  let config = { ..@files.FilesConfig::new(root), stream_threshold: 9L, }
  let app = @web.App::new()
    .try_get("/static/{path:*}", @files.files(config, prefix="/static"))
    .try_get(
      "/untagged/{path:*}",
      @files.files({ ..config, etags: false, }, prefix="/untagged"),
    )
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      let status = @process.run(
        "python3",
        ["-I", "-B", "-c", verifier, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(status.exit_code, 0)
    })
  })
}
