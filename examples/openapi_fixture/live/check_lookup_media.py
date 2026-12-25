"""Check served catalog capabilities and both negotiated item representations."""

from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time


ACTOR_VARY = "X-Catalog-Actor"
NEGOTIATED_VARY = "Accept, X-Catalog-Actor"


def exchange(port, method, path, *, headers=None, body=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        connection.request(method, path, body=body, headers=headers or {})
        reply = connection.getresponse()
        return reply.status, reply.headers, reply.read()
    finally:
        connection.close()


def check_capabilities(port, paths):
    collection = paths["/catalog"]
    operation = collection["options"]
    assert operation["operationId"] == "catalogCapabilities"
    assert "requestBody" not in operation
    assert "options" not in paths["/catalog/{item}"]  # implicit only
    declared = operation["responses"]["204"]
    assert "content" not in declared
    expected = {
        "allow": "GET, HEAD, POST, OPTIONS",
        "accept-post": "application/json",
    }
    assert declared["headers"] == {
        name: {"schema": {"type": "string", "enum": [value]}}
        for name, value in (("Allow", expected["allow"]), ("Accept-Post", expected["accept-post"]))
    }
    with socket.create_connection(("127.0.0.1", port), timeout=3) as connection:
        connection.sendall(
            b"OPTIONS /catalog HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        )
        with connection.makefile("rb") as raw:
            wire = raw.read(4096)
    head, separator, body = wire.partition(b"\r\n\r\n")
    assert separator and not body
    status, *fields = head.split(b"\r\n")
    assert status.split()[1] == b"204"
    for key, value in expected.items():
        matching = [field.partition(b":")[2].strip().decode("ascii") for field in fields
                    if field.partition(b":")[0].decode("ascii").lower() == key]
        assert matching == [value], matching
    assert expected["accept-post"] in collection["post"]["requestBody"]["content"]
    return expected["accept-post"]


def check_lookup_validation(port, lookup):
    # A declared scalar locale is projected by the same singleton rule as
    # other string query contracts; include_note has its own typed 400 path.
    duplicate = {"path": "/locale", "code": "duplicate_field", "args": {}}
    bad_actor = {"path": "/X-Catalog-Actor", "code": "length",
                 "args": {"min": 2, "max": 24}}
    receipts = []
    for headers, expected_errors in (
        ({}, [duplicate]), ({"X-Catalog-Actor": "x"}, [duplicate, bad_actor]),
    ):
        status, response_headers, raw = exchange(
            port, "GET", "/catalog/oak?locale=fr&locale=en", headers=headers,
        )
        assert status == 422, (status, raw)
        assert response_headers.get_content_type() == "application/json"
        assert response_headers.get_content_type() in lookup["responses"]["422"]["content"]
        body = json.loads(raw)
        assert body == {"schema_version": 1, "errors": expected_errors}
        vary = response_headers.get_all("Vary")
        assert vary == [ACTOR_VARY]
        assert lookup["responses"]["422"]["headers"]["Vary"]["schema"] == {
            "type": "string", "enum": [ACTOR_VARY],
        }
        receipts.append((vary[0], body))
    return receipts


def check(port):
    status, _, document = exchange(port, "GET", "/openapi.json")
    assert status == 200
    document = json.loads(document)
    paths = document["paths"]
    accepted_post = check_capabilities(port, paths)
    lookup = paths["/catalog/{item}"]["get"]
    assert lookup["operationId"] == "lookup"
    queries = {parameter["name"]: parameter for parameter in lookup["parameters"]
               if parameter["in"] == "query"}
    assert queries == {
        "include_note": {"name": "include_note", "in": "query", "required": False,
                         "schema": {"type": "boolean"}},
        "locale": {"name": "locale", "in": "query", "required": True,
                   "schema": {"type": "string", "minLength": 1}},
    }
    check_lookup_validation(port, lookup)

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
                                  headers={"Content-Type": accepted_post},
                                  body=json.dumps({"title": title, "note": "ok"}).encode())
    assert status == 201
    location = headers["Location"]
    target = location + "?locale=fr"
    status, headers, body = exchange(port, "GET", target)
    assert status == 200 and headers.get_all("Vary") == [NEGOTIATED_VARY]
    assert headers.get_all("Content-Type") == ["application/json"]
    item = json.loads(body)
    assert item == {"item": location.rsplit("/", 1)[1], "locale": "fr", "title": title, "note": "ok"}

    for value, expected in (("true", item), ("false", {k: v for k, v in item.items() if k != "note"})):
        status, headers, body = exchange(port, "GET", f"{target}&include_note={value}")
        assert status == 200 and headers.get_all("Content-Type") == ["application/json"]
        assert json.loads(body) == expected

    status, headers, body = exchange(
        port, "GET", target,
        headers={"Accept": "application/json;q=0.2, text/plain;q=0.9"},
    )
    assert status == 200 and headers.get_all("Vary") == [NEGOTIATED_VARY]
    assert headers.get_all("Content-Type") == ["text/plain; charset=utf-8"]
    assert body == title.encode("utf-8")
    check_nullable_patch(port, paths, location, item)
    check_batch(port, document)
    check_capture_alias(port, paths)


def check_capture_alias(port, paths):
    # The PUT handler uses "record" locally; both methods describe the same
    # wire resource using the first selected declaration's parameter "item".
    assert "/catalog/{record}" not in paths
    item = paths["/catalog/{item}"]
    for verb, operation in (("get", "lookup"), ("put", "replaceItem")):
        assert item[verb]["operationId"] == operation
        assert [p["name"] for p in item[verb]["parameters"] if p["in"] == "path"] == ["item"]

    with closing(http.client.HTTPConnection("127.0.0.1", port, timeout=3)) as peer:
        peer.request("PUT", "/catalog/oak", body=json.dumps({"title": "Cedar"}),
                     headers={"Content-Type": "application/json"})
        with peer.getresponse() as reply:
            assert reply.status == 200 and json.load(reply) == {"title": "Cedar"}
        connection = peer.sock
        assert connection is not None
        peer.request("GET", "/catalog/oak?locale=fr")
        assert peer.sock is connection
        with peer.getresponse() as reply:
            assert reply.status == 200
            assert json.load(reply) == {"item": "oak", "locale": "fr", "title": "Cedar"}


def check_nullable_patch(port, paths, location, original):
    item_path = paths["/catalog/{item}"]
    patch = item_path["patch"]
    string_note = {"type": "string", "minLength": 2, "maxLength": 3}
    request = patch["requestBody"]["content"]["application/json"]["schema"]
    assert request["properties"]["note"] == {**string_note, "nullable": True}
    assert "note" not in request.get("required", [])
    response = patch["responses"]["200"]["content"]["application/json"]["schema"]
    assert response["properties"]["note"] == string_note
    for operation in (paths["/catalog"]["post"], item_path["put"]):
        schema = operation["requestBody"]["content"]["application/json"]["schema"]
        assert schema["properties"]["note"] == string_note

    patch_headers = {"Content-Type": "application/json"}
    expected = {k: v for k, v in original.items() if k not in ("item", "locale")}
    expected["title"] = "Café & Atlas"
    for payload in ({"title": expected["title"]}, {"note": None}):
        if "note" in payload:
            del expected["note"]
        status, _, body = exchange(port, "PATCH", location, headers=patch_headers,
                                   body=json.dumps(payload).encode())
        assert status == 200 and json.loads(body) == expected
        status, _, body = exchange(port, "GET", location + "?locale=fr")
        assert status == 200 and json.loads(body) == {
            "item": original["item"], "locale": "fr", **expected,
        }
        status, _, body = exchange(port, "GET", "/catalog")
        assert status == 200
        matching = [row for row in json.loads(body) if row["item"] == original["item"]]
        assert matching == [{"item": original["item"], **expected}]


def check_batch(port, document):
    target = "/catalog/batch/import"
    batch = document["paths"][target]["post"]
    assert batch["operationId"] == "createBatch"
    request = batch["requestBody"]
    assert request["required"] is True
    reference = request["content"]["application/json"]["schema"]["$ref"]
    assert reference == "#/components/schemas/CatalogImport"
    assert document["components"]["schemas"]["CatalogImport"]["type"] == "array"

    expected = []
    for chunked, items in (
        (False, [{"title": "Birch", "priority": 3}]),
        (True, [{"title": "Café", "priority": 2}, {"title": "書架"}]),
    ):
        raw = json.dumps(items, ensure_ascii=False).encode()
        headers = {"Content-Type": "application/json"}
        body = raw
        if chunked:
            split = raw.index("é".encode()) + 1
            headers["Transfer-Encoding"] = "chunked"
            body = iter([raw[:split], raw[split:]])
        else:
            headers["Content-Length"] = str(len(raw))
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
        try:
            connection.request("POST", target, body=body, headers=headers, encode_chunked=chunked)
            with connection.getresponse() as reply:
                assert reply.status == 201, reply.status
                assert reply.getheader("Content-Type").split(";", 1)[0] == "text/plain"
                assert reply.read() == f"Created {len(items)} items".encode()
        finally:
            connection.close()
        for item in items:
            expected.append({"item": f"item-{len(expected) + 2}", **item})

    status, _, body = exchange(port, "GET", "/catalog")
    assert status == 200
    assert [item for item in json.loads(body) if item.get("title") in
            {entry["title"] for entry in expected}] == expected


def check_vary_contract(port):
    # This focused check is read-only, and uses an independent JSON Schema
    # validator for the affected header and media schema objects.
    from jsonschema import Draft4Validator

    status, _, document = exchange(port, "GET", "/openapi.json")
    assert status == 200
    lookup = json.loads(document)["paths"]["/catalog/{item}"]["get"]
    target = "/catalog/oak?locale=en"
    item = {"item": "oak", "locale": "en", "title": "Oak"}
    receipts = []
    for actor in (None, "Ada", "Lin"):
        expected_json = item if actor is None else {**item, "actor": actor}
        for accept, expected_status, expected_media, expected in (
            ("application/json", 200, "application/json", expected_json),
            ("text/plain", 200, "text/plain", "Oak"),
            ("image/png", 406, "text/plain", "not acceptable"),
        ):
            request_headers = {"Accept": accept}
            if actor is not None:
                request_headers[ACTOR_VARY] = actor
            status, headers, raw = exchange(port, "GET", target, headers=request_headers)
            assert status == expected_status and headers.get_content_type() == expected_media
            declaration = lookup["responses"][str(status)]
            schema = declaration["content"][expected_media]["schema"]
            Draft4Validator.check_schema(schema)
            body = json.loads(raw) if expected_media == "application/json" else raw.decode()
            Draft4Validator(schema).validate(body)
            assert body == expected
            receipts.append((status, headers.get_all("Vary"), NEGOTIATED_VARY))
    print("Same URL: JSON display values differ; plain and 406 receipts are unchanged")
    status, headers, raw = exchange(
        port, "GET", "/catalog/cedar?locale=en", headers={ACTOR_VARY: "Ada"},
    )
    assert status == 404 and headers.get_content_type() == "text/plain"
    assert raw == b"Item not found"
    Draft4Validator(lookup["responses"]["404"]["content"]["text/plain"]["schema"]).validate(raw.decode())
    receipts.append((status, headers.get_all("Vary"), ACTOR_VARY))
    for status, vary, expected in receipts:
        assert vary == [expected], (status, vary, expected)
        declaration = lookup["responses"][str(status)]
        header = declaration["headers"]["Vary"]["schema"]
        assert header == {"type": "string", "enum": [expected]}
        Draft4Validator.check_schema(header)
        Draft4Validator(header).validate(vary[0])

    # Reuse the existing ordinary scalar- and display-validation fixtures.
    error = lookup["responses"]["422"]
    header = error["headers"]["Vary"]["schema"]
    media = error["content"]["application/json"]["schema"]
    Draft4Validator.check_schema(header)
    Draft4Validator.check_schema(media)
    for vary, body in check_lookup_validation(port, lookup):
        Draft4Validator(header).validate(vary)
        Draft4Validator(media).validate(body)
    from check import check_lookup_flag_errors
    check_lookup_flag_errors(port, lookup)
    # The route layer does not affect the collection or explicit HEAD route.
    for method, url, expected_status in (
        ("GET", "/catalog", 200), ("HEAD", "/catalog/oak", 202),
    ):
        status, headers, _ = exchange(port, method, url, headers={ACTOR_VARY: "Ada"})
        assert status == expected_status and headers.get_all("Vary") is None
    print("Lookup-only Vary headers and ordinary error contracts match the served document")


def main(binary, *, vary_only=False):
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
            if vary_only:
                check_vary_contract(port)
            else:
                check(port)
        finally:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
    if vary_only:
        print("Catalog Vary contract passed: negotiated JSON/plain 200, 406 and lookup errors")
    else:
        print("Catalog checks passed: served OPTIONS and media schemas, exact negotiated representations, Boolean true/false/omitted lookup, duplicate locale and header 422s, nullable PATCH preserve/clear, fixed-length/chunked JSON batch readback, and named GET/PUT capture aliases")


if __name__ == "__main__":
    main(sys.argv[1], vary_only=sys.argv[2:] == ["--vary-contract-only"])
