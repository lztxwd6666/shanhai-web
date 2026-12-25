"""Verify catalog negotiation, redirects, and named links on owned loopback."""
from html.parser import HTMLParser
import argparse
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
from urllib.parse import urlencode

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from dev_process import owns_socket


def ready(server, port):
    deadline = time.monotonic() + 3
    while server.poll() is None and time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return
        except ConnectionRefusedError:
            time.sleep(0.025)
    raise RuntimeError("catalog example did not start")


def check(port, accept, status, media_type, expected):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        headers = {} if accept is None else {"Accept": accept}
        conn.request("GET", "/catalog/preview", headers=headers)
        with conn.getresponse() as reply:
            assert reply.status == status, (accept, reply.status)
            assert reply.getheader("Content-Type") == f"{media_type}; charset=utf-8"
            assert reply.getheader("Vary").lower() == "accept"
            assert reply.read(len(expected) + 1) == expected
    finally:
        conn.close()


def check_receipt_preview(port):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        cases = (
            ("autumn", "text/html", 200, "text/html; charset=utf-8",
             b"<main><h1>Catalog receipt preview</h1></main>"),
            ("autumn", "text/plain", 404, "text/plain; charset=utf-8",
             b"Catalog receipt not available"),
            ("spring", "text/plain", 200, "text/plain; charset=utf-8",
             b"Catalog receipt: spring"),
            ("autumn", "image/png", 406, "text/plain; charset=utf-8",
             b"not acceptable"),
            ("autumn", "text/html", 200, "text/html; charset=utf-8",
             b"<main><h1>Catalog receipt preview</h1></main>"),
        )
        for edition, accept, status, content_type, body in cases:
            conn.request("GET", "/catalog/receipt?edition=" + edition,
                         headers={"Accept": accept})
            with conn.getresponse() as reply:
                assert reply.status == status, (edition, accept, reply.status)
                assert reply.getheader("Content-Type") == content_type
                assert reply.read() == body
                assert reply.headers.get_all("Vary") == ["Accept"], (edition, accept)
        # The ordinary nonnegotiated 404 on the same connection must not
        # inherit the previous handler's representation metadata.
        conn.request("GET", "/catalog/missing")
        with conn.getresponse() as reply:
            assert reply.status == 404
            assert reply.headers.get_all("Vary") is None
            reply.read()
    finally:
        conn.close()
    print("Catalog receipt: negotiated 200, raised 404 and fallback 406 preserve exactly Vary: Accept")


def check_revalidation(port, original, *, date_only_wildcard=False):
    target = "/catalog/specials" if date_only_wildcard else "/catalog/preview"
    def exchange(method, tag=None, accept=None, since=None):
        request = (
            f"{method} {target} HTTP/1.1\r\n"
            "Host: localhost\r\nConnection: close\r\n"
            + (f"If-None-Match: {tag}\r\n" if tag is not None else "")
            + (f"If-Modified-Since: {since}\r\n" if since is not None else "")
            + (f"Accept: {accept}\r\n" if accept is not None else "")
            + "\r\n"
        ).encode("utf-8")
        with socket.create_connection(("127.0.0.1", port), timeout=2) as conn:
            conn.sendall(request)
            wire = bytearray()
            while chunk := conn.recv(4096):
                wire.extend(chunk)
                assert len(wire) < 8192
        head, separator, body = bytes(wire).partition(b"\r\n\r\n")
        assert separator
        lines = head.split(b"\r\n")
        fields = dict((name.lower(), value.strip()) for name, value in
                      (line.split(b":", 1) for line in lines[1:]))
        return lines[0].split()[1], fields, body

    status, fields, body = exchange("GET")
    assert status == b"200" and body == original
    if date_only_wildcard:
        assert fields[b"last-modified"] == b"Sat, 19 Dec 2026 12:00:00 GMT"
        assert fields[b"cache-control"] == b"public, max-age=0"
        assert b"etag" not in fields
        for method in ("GET", "HEAD"):
            status, metadata, body = exchange(method, "*", since="Sat, 19 Dec 2026 11:59:59 GMT")
            assert status == b"304" and body == b""
            for name in (b"last-modified", b"cache-control"):
                assert metadata[name] == fields[name]
            assert metadata.keys().isdisjoint({b"etag", b"content-length", b"transfer-encoding"})
        print("Catalog specials: exact date-only 200 and bodyless wildcard GET/HEAD 304 without ETag")
        return
    assert fields[b"etag"] == '"catalog-html-書架-v1"'.encode("utf-8")
    tag = fields[b"etag"].decode("utf-8")
    for method in ("GET", "HEAD"):
        status, metadata, body = exchange(method, "W/" + tag)
        assert status == b"304" and body == b""
        assert metadata[b"etag"] == fields[b"etag"]
        assert metadata[b"vary"].lower() == b"accept"
        assert b"content-length" not in metadata
        assert b"transfer-encoding" not in metadata
    status, metadata, body = exchange("GET")
    assert status == b"200" and metadata[b"etag"] == fields[b"etag"] and body == original
    status, plain, body = exchange("GET", tag, "text/plain")
    assert status == b"200" and plain[b"etag"] != fields[b"etag"]
    assert body == "Catalog: Café & Tea, Field Notes".encode()
    plain_tag = plain[b"etag"].decode("ascii")
    assert plain_tag == '"catalog-text-v1"'
    for method in ("GET", "HEAD"):
        status, metadata, body = exchange(method, "W/" + plain_tag, "text/plain")
        assert status == b"304" and body == b""
        assert metadata[b"etag"] == plain[b"etag"] and metadata[b"vary"].lower() == b"accept"
    modified = "Sat, 19 Dec 2026 12:00:00 GMT"
    assert fields[b"last-modified"] == modified.encode()
    for method in ("GET", "HEAD"):
        for since in (modified, "Sat, 19 Dec 2026 12:00:01 GMT"):
            status, metadata, body = exchange(method, since=since)
            assert status == b"304" and body == b""
            assert metadata[b"last-modified"] == modified.encode()
            assert metadata[b"etag"] == fields[b"etag"]
            assert metadata[b"vary"].lower() == b"accept"
            assert b"content-length" not in metadata and b"transfer-encoding" not in metadata
        status, metadata, body = exchange(method, since="Sat, 19 Dec 2026 11:59:59 GMT")
        assert status == b"200" and body == (original if method == "GET" else b"")
        status, metadata, body = exchange(method, '"previous-edition"', since=modified)
        assert status == b"200" and body == (original if method == "GET" else b"")
    print("Catalog preview: exact UTF-8 and ASCII ETags revalidate GET and HEAD without body")


def check_redirect(port):
    slash_target = "/catalog/summary/?edition=summer%20guide"
    target = "/catalog/summary?edition=summer%20guide"
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", slash_target)
        with conn.getresponse() as reply:
            assert reply.status == 308
            location = reply.getheader("Location")
            assert location == target
            reply.read(1024)
        conn.request("GET", location)
        with conn.getresponse() as reply:
            assert reply.status == 200
            assert reply.read(1024) == b"Catalog edition: summer guide"
    finally:
        conn.close()

    # HTTPConnection suppresses HEAD bodies; inspect the actual wire instead.
    with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
        client.sendall(
            f"HEAD {slash_target} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".encode("ascii")
        )
        with client.makefile("rb") as response:
            wire = response.read(2048)
    head, boundary, body = wire.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n")
    assert boundary and not body and lines[0].split()[1] == b"308", wire
    locations = [
        line.split(b":", 1)[1].strip()
        for line in lines[1:] if line.lower().startswith(b"location:")
    ]
    assert locations == [target.encode("ascii")], wire


def check_browse_link(server, port):
    class Links(HTMLParser):
        def __init__(self):
            super().__init__()
            self.hrefs = []

        def handle_starttag(self, tag, attrs):
            if tag == "a":
                self.hrefs.extend(value for name, value in attrs if name == "href")

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        assert server.poll() is None and owns_socket(server.pid, port, "0A")
        conn.connect()
        peer = conn.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while not owns_socket(server.pid, port, "01", peer=peer):
            if server.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("catalog worker did not accept the owned connection")
            time.sleep(0.025)
        conn.request("GET", "/catalog/browse")
        with conn.getresponse() as reply:
            assert reply.status == 200, reply.status
            assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
            html = reply.read(4096)
            assert len(html) < 4096
            parser = Links()
            parser.feed(html.decode())
            parser.close()
        assert parser.hrefs == [
            "/catalog/shelves/new%20books/%C3%A9t%C3%A9/Volume%201",
            "/catalog/items/0042",
            "/catalog/items/oak_2",
            "/catalog/summary?edition=summer%20%26%20winter&copy",
        ], parser.hrefs
        assert b'href="/catalog/summary?edition=summer%20%26%20winter&amp;copy"' in html, html
        conn.request("GET", parser.hrefs[3])
        with conn.getresponse() as reply:
            assert (reply.status, reply.getheader("Content-Type")) == (
                200, "text/plain; charset=utf-8",
            )
            assert reply.read(1024) == b"Catalog edition: summer & winter"
        conn.request("GET", parser.hrefs[0])
        with conn.getresponse() as reply:
            assert reply.status == 200, reply.status
            assert reply.getheader("Content-Type") == "text/plain; charset=utf-8"
            assert reply.read(1024).decode() == "Shelf: new books; Item: été/Volume 1"
        for path, expected in (
            (parser.hrefs[1], b"<main><h1>Catalog item 0042</h1></main>"),
            (parser.hrefs[2], b"<main><h1>Catalog edition oak_2</h1></main>"),
            ("/catalog/items/new", b"<main><h1>New catalog item</h1></main>"),
        ):
            conn.request("GET", path)
            with conn.getresponse() as reply:
                assert reply.status == 200, (path, reply.status)
                assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
                assert reply.read(len(expected) + 1) == expected, path
        for suffix, expected in (
            ("2027", "Featured archive: new books/2027"),
            ("2028", "Archive: new books/2028"),
            ("overview", "Archive overview: new books"),
        ):
            conn.request("GET", "/catalog/collections/new%20books/archive/" + suffix)
            with conn.getresponse() as reply:
                assert reply.status == 200
                assert reply.getheader("Content-Type") == "text/plain; charset=utf-8"
                assert reply.read(1024).decode() == expected
    finally:
        conn.close()
    print("Catalog browse: checked reverse-route and bookmark escapes preserve exact decoded path/query values")
    print("Catalog archive: specific literal, numeric constraint, and nonmatching literal all reachable")


def check_search(port):
    class SearchForm(HTMLParser):
        def __init__(self):
            super().__init__()
            self.form = None
            self.query = None

        def handle_starttag(self, tag, attrs):
            attrs = dict(attrs)
            if tag == "form":
                self.form = (attrs.get("action"), attrs.get("method"))
            if tag == "input" and attrs.get("name") == "q":
                self.query = attrs.get("value")

    for target, query, raw in (
        ("/catalog/search", "",
         "<article>Café &amp; Tea</article><hr><article>Field Notes</article>"),
        ("/catalog/search?q=Caf%C3%A9+%26+Tea", "Café & Tea",
         "<article>Café &amp; Tea</article>"),
        ("/catalog/search?q=Stationery", "Stationery", "<p>No matching titles.</p>"),
    ):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", target)
            with conn.getresponse() as reply:
                assert reply.status == 200
                assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
                text = reply.read(4096).decode()
                form = SearchForm()
                form.feed(text)
                form.close()
                assert form.form == ("/catalog/search", "get")
                assert form.query == query
                escaped = query.replace("&", "&amp;")
                assert text == (
                    '<main><h1>Search catalog</h1><form action="/catalog/search" method="get">'
                    '<label>Title <input name="q" value="' + escaped +
                    '"></label><button>Search</button></form>' + raw +
                    '<footer>Catalog demo</footer></main>'
                )
        finally:
            conn.close()
    print("Catalog search: all titles, one escaped match, and empty state verified")


def check_comparison(port):
    class ComparisonForm(HTMLParser):
        def __init__(self):
            super().__init__()
            self.form = None
            self.selects = []

        def handle_starttag(self, tag, attrs):
            attrs = dict(attrs)
            if tag == "form":
                self.form = (attrs.get("action"), attrs.get("method"))
            elif tag == "select":
                assert attrs.get("name") == "item"
                self.selects.append([])
            elif tag == "option":
                self.selects[-1].append(attrs.get("value"))

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", "/catalog/compare")
        with conn.getresponse() as reply:
            assert reply.status == 200
            assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
            form = ComparisonForm()
            text = reply.read(4096).decode()
            form.feed(text)
            form.close()
            assert form.form == ("/catalog/compare", "post")
            assert form.selects == [["Café & Tea", "Field Notes"]] * 2
            assert 'value="Café &amp; Tea"' in text
        selected = [("item", form.selects[0][1]), ("item", form.selects[1][0])]
        conn.request("POST", form.form[0], body=urlencode(selected),
                     headers={"Content-Type": "application/x-www-form-urlencoded"})
        with conn.getresponse() as reply:
            assert (reply.version, reply.status, reply.read(16)) == (11, 303, b"")
            target = reply.getheader("Location")
            assert target == "/catalog/compare?item=Field%20Notes&item=Caf%C3%A9%20%26%20Tea"
        expected = (
            "<main><h1>Compare catalog titles</h1><article>Field Notes</article><hr>"
            "<article>Café &amp; Tea</article><footer>Catalog demo</footer></main>"
        )
        for _ in range(2):
            conn.request("GET", target)
            with conn.getresponse() as reply:
                assert (reply.version, reply.status) == (11, 200)
                assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
                assert reply.read(4096).decode() == expected
    finally:
        conn.close()
    print("Catalog comparison: 303 redirect and repeatable GET preserve submitted order")


def check_suggestions(server, port):
    def submit(language, title, status):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        assert server.poll() is None and owns_socket(server.pid, port, "0A")
        try:
            conn.connect()
            peer = conn.sock.getsockname()[1]
            deadline = time.monotonic() + 1
            while not owns_socket(server.pid, port, "01", peer=peer):
                if server.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("catalog worker did not accept the owned connection")
                time.sleep(0.025)
            conn.request("POST", "/catalog/suggestions/submit", urlencode({"title": title}),
                         headers={"Accept-Language": language,
                                  "Content-Type": "application/x-www-form-urlencoded"})
            with conn.getresponse() as reply:
                assert reply.status == status
                assert reply.getheader("Content-Type") == "application/json"
                assert reply.getheader("Content-Language") == language
                assert reply.getheader("Vary").lower() == "accept-language"
                data = reply.read(2049)
                assert len(data) <= 2048
                return json.loads(data)
        finally:
            conn.close()

    for language, message in (
        ("en", "Enter a title between 1 and 120 characters."),
        ("fr", "Saisissez un titre de 1 à 120 caractères."),
    ):
        assert submit(language, "", 422) == {
            "schema_version": 1,
            "errors": [{"path": "/title", "code": "length",
                        "args": {"min": 1, "max": 120}, "message": message}],
        }
    assert submit("fr", "  Café & Tea  ", 200) == {
        "status": "received", "title": "Café & Tea",
    }
    print("Catalog suggestion verified: stable validation in English/French and ordinary form receipt")


def check_typed_query(server, port, *, form=False):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    assert server.poll() is None and owns_socket(server.pid, port, "0A")
    try:
        conn.connect()
        peer = conn.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while not owns_socket(server.pid, port, "01", peer=peer):
            if server.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("catalog worker did not accept the owned connection")
            time.sleep(0.025)
        if form:
            body = urlencode({"quantity": "3", "gift_wrap": "1"})
            conn.request("POST", "/catalog/reservations/quote", body,
                         headers={"Content-Type": "application/x-www-form-urlencoded"})
        else:
            conn.request("GET", "/catalog/selection?limit=12&available=true")
        with conn.getresponse() as reply:
            assert reply.status == 200 and reply.version == 11
            assert reply.getheader("Content-Type") == "application/json"
            raw = reply.read(256)
            expected = (b'{"quantity":3,"gift_wrap":true,"total_cents":5650}' if form
                        else b'{"limit":12,"available":true}')
            assert raw == expected
    finally:
        conn.close()
    if form:
        print("Typed reservation quote verified: quantity, gift-wrap and total")
    else:
        print("Typed catalog selection verified: integer limit and boolean availability")


def check_streamed_form(server, port):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    assert server.poll() is None and owns_socket(server.pid, port, "0A")
    try:
        conn.connect()
        peer = conn.sock.getsockname()[1]
        deadline = time.monotonic() + 1
        while not owns_socket(server.pid, port, "01", peer=peer):
            if server.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("catalog worker did not accept the owned connection")
            time.sleep(0.025)
        conn.putrequest("POST", "/catalog/suggestions/preview")
        conn.putheader("Content-Type", "application/x-www-form-urlencoded")
        conn.putheader("Transfer-Encoding", "chunked")
        conn.putheader("Connection", "close")
        conn.endheaders()
        for part in (b"title=Caf%C", b"3%A9+%26+Tea&tag=%E6%9B", b"%B8%E6%9E%B6&tag=Caf%C3%A9"):
            conn.send(f"{len(part):x}\r\n".encode("ascii") + part + b"\r\n")
        conn.send(b"0\r\n\r\n")
        with conn.getresponse() as reply:
            assert reply.version == 11 and reply.status == 200
            assert reply.getheader("Content-Type") == "application/json"
            assert json.loads(reply.read(256)) == {
                "status": "previewed", "title": "Café & Tea", "tags": ["書架", "Café"],
            }
    finally:
        conn.close()
    print("HTTP/1.1 streamed form validates the UTF-8 title and ordered repeated tags")


def check_streamed_html(port):
    def fetch(path, *, chunked):
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            connection.request("GET", path)
            with connection.getresponse() as reply:
                assert (reply.version, reply.status) == (11, 200)
                assert reply.getheader("Content-Type") == "text/html; charset=utf-8"
                assert reply.chunked is chunked
                return reply.read(4096)
        finally:
            connection.close()

    expected = (
        "<main><h1>Catalog</h1><article>Café &amp; Tea</article><hr>"
        "<article>Field Notes</article><footer>Catalog demo</footer></main>"
    ).encode()
    assert fetch("/catalog/stream", chunked=True) == fetch("/catalog", chunked=False) == expected
    print("Catalog streamed HTML: byte-for-byte parity with the buffered escaped UTF-8 page")


def main(binary, *, search_only=False, compare_only=False, revalidate_only=False, suggestions_only=False, typed_query_only=False,
         typed_form_only=False, streamed_form_only=False, streamed_html_only=False, wildcard_only=False, browse_only=False, receipt_only=False):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    env = {key: value for key, value in os.environ.items() if not key.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    with subprocess.Popen([str(Path(binary).resolve(strict=True))], env=env) as server:
        try:
            if suggestions_only or typed_query_only or typed_form_only or streamed_form_only:
                deadline = time.monotonic() + 3
                while not owns_socket(server.pid, port, "0A"):
                    if server.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("catalog worker did not open its owned listener")
                    time.sleep(0.025)
                if streamed_form_only:
                    check_streamed_form(server, port)
                elif typed_query_only or typed_form_only:
                    check_typed_query(server, port, form=typed_form_only)
                else:
                    check_suggestions(server, port)
                return
            ready(server, port)
            if receipt_only:
                check_receipt_preview(port)
                return
            if browse_only:
                check_browse_link(server, port)
                return
            if streamed_html_only:
                check_streamed_html(port)
                return
            if compare_only:
                check_comparison(port)
                return
            specials = (
                "<main><h1>Specials</h1><article>Café &amp; Tea</article>"
                "<footer>Catalog demo</footer></main>"
            ).encode()
            if wildcard_only:
                check_revalidation(port, specials, date_only_wildcard=True)
                return
            html = (
                "<main><h1>Catalog</h1><article>Café &amp; Tea</article><hr>"
                "<article>Field Notes</article><footer>Catalog demo</footer></main>"
            ).encode()
            if revalidate_only:
                check_revalidation(port, html)
                return
            check_search(port)
            if search_only:
                return
            check_comparison(port)
            check_streamed_html(port)
            check_suggestions(server, port)
            check(port, None, 200, "text/html", html)
            check_revalidation(port, html)
            check_revalidation(port, specials, date_only_wildcard=True)
            check(port, "text/html;q=0.2, text/plain;q=0.9", 200, "text/plain",
                  "Catalog: Café & Tea, Field Notes".encode())
            check(port, "image/png", 406, "text/plain", b"not acceptable")
            check_receipt_preview(port)
            check_redirect(port)
            check_browse_link(server, port)
            print("Catalog preview: verified HTML default, weighted text and 406 with Vary: Accept; GET/HEAD redirect preserves query; generated shelf, numeric detail and word edition links followed; literal new-item page verified")
        finally:
            server.terminate()
            try:
                server.wait(timeout=2)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("run without -O")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--search-only", action="store_true",
                        help="verify only ordinary server-rendered query results")
    mode.add_argument("--compare-only", action="store_true",
                      help="verify the ordinary URL-encoded comparison form")
    mode.add_argument("--revalidate-only", action="store_true",
                      help="verify ordinary conditional GET/HEAD of the preview")
    mode.add_argument("--suggestions-only", action="store_true",
                      help="verify the localized catalog suggestion form")
    mode.add_argument("--typed-query-only", action="store_true",
                      help="verify the required typed catalog selection query")
    mode.add_argument("--typed-form-only", action="store_true",
                      help="verify the typed reservation quote form")
    mode.add_argument("--streamed-form-only", action="store_true",
                      help="verify a normal two-chunk URL-encoded preview")
    mode.add_argument("--streamed-html-only", action="store_true",
                      help="verify streamed HTML and exact buffered UTF-8 parity")
    mode.add_argument("--wildcard-only", action="store_true",
                      help="verify positive wildcard revalidation of the date-only catalog specials")
    mode.add_argument("--browse-only", action="store_true",
                      help="verify the generated catalog links in the parsed HTML")
    mode.add_argument("--receipt-only", action="store_true",
                      help="verify negotiation-dependent success, typed error and fallback")
    args = parser.parse_args()
    main(args.binary, search_only=args.search_only, compare_only=args.compare_only,
         revalidate_only=args.revalidate_only, suggestions_only=args.suggestions_only,
         typed_query_only=args.typed_query_only, typed_form_only=args.typed_form_only,
         streamed_form_only=args.streamed_form_only, streamed_html_only=args.streamed_html_only,
         wildcard_only=args.wildcard_only, browse_only=args.browse_only,
         receipt_only=args.receipt_only)
