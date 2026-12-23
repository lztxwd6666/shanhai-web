"""Compare the served catalog item contract to both negotiated representations."""

import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time


def exchange(port, method, path, *, headers=None, body=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        connection.request(method, path, body=body, headers=headers or {})
        reply = connection.getresponse()
        return reply.status, reply.headers, reply.read()
    finally:
        connection.close()


def check(port):
    status, _, document = exchange(port, "GET", "/openapi.json")
    assert status == 200
    lookup = json.loads(document)["paths"]["/catalog/{item}"]["get"]
    assert lookup["operationId"] == "lookup"
    success = lookup["responses"]["200"]
    assert success["description"] == "Lookup"
    content = success["content"]
    assert set(content) == {"application/json", "text/plain"}
    assert content["text/plain"] == {"schema": {"type": "string"}}
    schema = content["application/json"]["schema"]
    assert schema["type"] == "object"
    assert set(schema["required"]) == {"item", "locale", "title"}
    assert schema["properties"]["title"]["type"] == "string"
    assert schema["properties"]["note"] == {"type": "string", "minLength": 2, "maxLength": 3}

    title = 'Café "Special"'
    status, headers, _ = exchange(port, "POST", "/catalog",
                                  headers={"Content-Type": "application/json"},
                                  body=json.dumps({"title": title, "note": "ok"}).encode())
    assert status == 201
    location = headers["Location"]
    target = location + "?locale=fr"
    status, headers, body = exchange(port, "GET", target)
    assert status == 200 and headers.get_all("Vary") == ["Accept"]
    assert headers.get_all("Content-Type") == ["application/json"]
    item = json.loads(body)
    assert item == {"item": location.rsplit("/", 1)[1], "locale": "fr", "title": title, "note": "ok"}

    status, headers, body = exchange(
        port, "GET", target,
        headers={"Accept": "application/json;q=0.2, text/plain;q=0.9"},
    )
    assert status == 200 and headers.get_all("Vary") == ["Accept"]
    assert headers.get_all("Content-Type") == ["text/plain; charset=utf-8"]
    assert body == title.encode("utf-8")


def main(binary):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    with subprocess.Popen([str(Path(binary).resolve()), "serve"],
                          env={**os.environ, "SHANHAI_PORT": str(port)}) as process:
        try:
            for _ in range(50):
                if process.poll() is not None:
                    raise RuntimeError("catalog process exited before accepting requests")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise RuntimeError("catalog process did not become ready")
            check(port)
        finally:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
    print("Catalog lookup: served shared JSON and plain-text schemas match both live responses")


if __name__ == "__main__":
    main(sys.argv[1])
