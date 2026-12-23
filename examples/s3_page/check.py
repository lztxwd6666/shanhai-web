"""Serve two ordinary S3-shaped pages and the second page's object on loopback."""

import http.server
import subprocess
import sys
import threading


PREFIX = "exports%2FCaf%C3%A9%20%26%20"
TOKEN = "page%2F%2B%3D%26amp%3B"
REQUESTS = (
    f"/catalog?list-type=2&max-keys=1000&prefix={PREFIX}",
    f"/catalog?continuation-token={TOKEN}&list-type=2&max-keys=1000&prefix={PREFIX}",
    "/catalog/exports/Caf%C3%A9%20%26%20Tea%20receipt.txt",
)
PAGES = (
    """<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <IsTruncated>true</IsTruncated>
  <Contents><Key>exports/Café &amp; Tea index.txt</Key></Contents>
  <NextContinuationToken>page/+=&amp;amp;</NextContinuationToken>
</ListBucketResult>""".encode(),
    """<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <IsTruncated>false</IsTruncated>
  <Contents><Key>exports/Café &amp; Tea receipt.txt</Key></Contents>
</ListBucketResult>""".encode(),
    b"receipt: published\n",
)


def main(binary):
    seen = []

    class Peer(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            index = len(seen)
            seen.append(self.path)
            assert self.path == REQUESTS[index], self.path
            body = PAGES[index]
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_args):
            pass

    with http.server.HTTPServer(("127.0.0.1", 0), Peer) as server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            subprocess.run([binary, str(server.server_port)], check=True, timeout=8)
        finally:
            server.shutdown()
            worker.join()
    assert tuple(seen) == REQUESTS
    print("S3 page fixture: verified two requests, exact continuation target and receipt bytes")


if __name__ == "__main__":
    main(sys.argv[1])
