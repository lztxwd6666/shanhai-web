"""Check generated schema and live catalog over owned IPv4 loopback."""
import argparse
from urllib.parse import quote, urlencode
from decimal import Decimal
import hashlib
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time

from jsonschema import Draft4Validator, Draft7Validator


def check_document_not_modified(port, tag):
    # Read the wire to detect a 304 payload that HTTPResponse would hide.
    with socket.create_connection(("127.0.0.1", port), timeout=3) as conn:
        conn.sendall(
            b"GET /openapi.json HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
            + b"If-None-Match: " + tag.encode("ascii") + b"\r\n\r\n"
        )
        with conn.makefile("rb") as response:
            wire = response.read(4096)
    header, separator, body = wire.partition(b"\r\n\r\n")
    assert separator and not body, wire
    status, *fields = header.split(b"\r\n")
    assert status.split()[1] == b"304", wire
    tags = [field.partition(b":")[2].strip() for field in fields
            if field.lower().startswith(b"etag:")]
    assert tags == [tag.encode("ascii")], wire


def check_single_segment_capture(port, paths):
    operation = paths["/catalog/{item}"]["get"]
    capture, = [p for p in operation["parameters"] if p["in"] == "path"]
    assert capture["name"] == "item" and capture["required"] is True
    validator = Draft4Validator(capture["schema"])
    # Serialize logical identifiers once, including a slash in a composite SKU.
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        for value, expected, valid in (
            ("oak", 200, True), ("paper%2Fwood", 404, True), ("paper/wood", 400, False),
        ):
            conn.request("GET", "/catalog/" + quote(value, safe="") + "?locale=en")
            with conn.getresponse() as reply:
                body = reply.read()
                assert reply.status == expected, (value, reply.status)
                if expected == 200:
                    assert json.loads(body) == {"item": "oak", "title": "Oak", "locale": "en"}
                elif expected == 404:
                    assert body == b"Item not found"  # selected the handler; no such item
            assert validator.is_valid(value) == valid, (value, capture["schema"])
    finally:
        conn.close()
    # These are decoded Unicode strings, not URI spellings. "%2F" as literal
    # text is representable (the wire escape would be "%252F").
    for value in ("...", ".hidden", "paper..wood", "Café 書架", "%2F", "\u0085"):
        validator.validate(value)
    for value in ("", ".", "..", "paper\\wood", "a\x00b", "a\x1fb", "a\x7fb", "a\nb"):
        assert not validator.is_valid(value), (value, capture["schema"])
    return capture


def check_lookup_flag_errors(port, lookup):
    # Both spellings of the flag are individually valid; repeating a scalar
    # query field is still a 400, not an object-contract 422.
    for query, reason in (("include_note=true&include_note=false", "repeated"),
                          ("include_note=maybe", "bad")):
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/catalog/oak?locale=en&" + query)
            with conn.getresponse() as reply:
                assert reply.status == 400, reply.status
                media_type = reply.headers.get_content_type()
                assert media_type == "text/plain", media_type
                vary = reply.headers.get_all("Vary")
                assert vary == ["X-Catalog-Actor"], vary
                message = reply.read().decode("utf-8")
            assert message == reason + " query parameter: include_note", message
            header = lookup["responses"]["400"]["headers"]["Vary"]["schema"]
            assert header == {"type": "string", "enum": ["X-Catalog-Actor"]}
            Draft4Validator.check_schema(header)
            Draft4Validator(header).validate(vary[0])
            content = lookup["responses"]["400"]["content"]
            assert set(content) == {media_type}, content
            schema = content[media_type]["schema"]
            assert schema == {"type": "string"}, schema
            Draft4Validator(schema).validate(message)
        finally:
            conn.close()


def check_head(port, status, length):
    # HTTPConnection.read() suppresses HEAD payloads, so check wire bytes.
    with socket.create_connection(("127.0.0.1", port), timeout=2) as conn:
        conn.sendall(b"HEAD /catalog/oak HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        with conn.makefile("rb") as response:
            wire = response.read(4096)
    header, separator, body = wire.partition(b"\r\n\r\n")
    assert separator and not body, wire
    assert int(header.split(b"\r\n", 1)[0].split()[1]) == status, wire
    assert f"content-length: {length}".encode() in header.lower().split(b"\r\n"), wire


def check_delete(port, target):
    # HTTPResponse would suppress any illegal bytes after a 204.
    with socket.create_connection(("127.0.0.1", port), timeout=2) as conn:
        conn.sendall(
            b"DELETE " + target.encode("ascii")
            + b" HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        )
        with conn.makefile("rb") as reply:
            wire = reply.read(4096)
    header, separator, body = wire.partition(b"\r\n\r\n")
    assert separator and not body, (target, wire)
    assert header.split(b"\r\n", 1)[0].split()[1] == b"204", (target, wire)


def check_allowed_methods(port, path, path_item):
    operation_keys = {"get", "head", "post", "put", "patch", "delete", "options", "trace"}
    expected = {key.upper() for key in path_item if key in operation_keys}
    expected.add("OPTIONS")
    if "GET" in expected:
        expected.add("HEAD")

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("OPTIONS", path)
        with conn.getresponse() as reply:
            tokens = reply.getheader("Allow", "").split(",")
            actual = [token.strip() for token in tokens]
            assert reply.status == 204, (path, reply.status)
            assert sorted(actual) == sorted(expected), (path, actual, sorted(expected))
    finally:
        conn.close()


def check_collection(port, schema, expected, *, target="/catalog"):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", target)
        with conn.getresponse() as reply:
            assert reply.status == 200
            assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
            body = json.loads(reply.read())
        Draft4Validator(schema).validate(body)
        assert body == expected, body
    finally:
        conn.close()


def check_created_item(port, location, schema, expected):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", location + "?locale=en")
        with conn.getresponse() as reply:
            assert reply.status == 200, (location, reply.status)
            assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
            actual = json.loads(reply.read())
        Draft4Validator(schema).validate(actual)
        assert actual == {**expected, "locale": "en"}, (location, actual)
    finally:
        conn.close()


def check_form_creation(port, document):
    paths = document["paths"]
    form_path = "/catalog/form/create"
    form = paths[form_path]["post"]
    form_media = "application/x-www-form-urlencoded"
    assert form["operationId"] == "createForm"
    assert form["requestBody"]["required"] is True
    form_schema = form["requestBody"]["content"][form_media]["schema"]
    assert form_schema["additionalProperties"] is False
    assert form_schema["properties"]["tags"] == {
        "type": "array", "items": {"type": "string"}, "minItems": 1, "maxItems": 2,
    }
    form_response = form["responses"]["201"]["content"]["application/json"]["schema"]
    assert form_response == form_schema
    form_items = [
        {"title": "Café & Tea", "tags": ["seasonal", "hot drinks"]},
        {"title": "Birch", "tags": ["wood"]},
    ]
    for item in form_items:
        fields = [("title", item["title"])] + [("tags", value) for value in item["tags"]]
        Draft4Validator(form_schema).validate(item)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("POST", form_path, body=urlencode(fields),
                         headers={"Content-Type": form_media})
            with conn.getresponse() as reply:
                assert reply.status == 201, reply.status
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                actual = json.loads(reply.read())
        finally:
            conn.close()
        Draft4Validator(form_response).validate(actual)
        assert actual == item, actual
    return form_items


def resolve_batch_request(document, schema):
    assert schema == {"$ref": "#/components/schemas/CatalogImport"}
    return document["components"]["schemas"]["CatalogImport"]


def check_root_contracts(port, document):
    paths = document["paths"]
    create = paths["/catalog"]["post"]
    batch = paths["/catalog/batch/import"]["post"]
    collection = paths["/catalog"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    lookup = paths["/catalog/{item}"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    declared_location = create["responses"]["201"]["headers"]["Location"]
    assert declared_location == {
        "description": "Relative path of the created catalog item",
        "schema": {"type": "string", "format": "uri-reference"},
    }
    first = {"title": "Pine", "priority": 1, "state": "draft"}
    group = [{"title": "Cedar", "priority": 5, "state": "published"},
             {"title": "Beech", "priority": 2}]
    for route, operation, body in (("/catalog", create, first),
                                   ("/catalog/batch/import", batch, group)):
        request = operation["requestBody"]["content"]["application/json"]["schema"]
        if route != "/catalog":
            request = resolve_batch_request(document, request)
        properties = request["properties"] if route == "/catalog" else request["items"]["properties"]
        assert properties["priority"] == {"type": "integer", "minimum": 1, "maximum": 5}
        Draft4Validator(request).validate(body)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("POST", route, body=json.dumps(body),
                         headers={"Content-Type": "Application/JSON; charset=utf-8"})
            with conn.getresponse() as reply:
                assert reply.status == 201, (route, reply.status)
                media = reply.getheader("Content-Type").split(";", 1)[0]
                payload = reply.read(4096)
                if route == "/catalog":
                    assert media == "application/json"
                    decoded = json.loads(payload)
                    assert decoded == first
                    created_location = reply.getheader("Location")
                    Draft4Validator(declared_location["schema"],
                                    format_checker=Draft7Validator.FORMAT_CHECKER).validate(created_location)
                    assert created_location == "/catalog/item-1"
                else:
                    assert media == "text/plain"
                    decoded = payload.decode()
                    assert decoded == "Created 2 items"
                response_schema = operation["responses"]["201"]["content"][media]["schema"]
                Draft4Validator(response_schema).validate(decoded)
        finally:
            conn.close()
    check_created_item(port, created_location, lookup, {"item": "item-1", **first})
    check_collection(port, collection, [
        {"item": "item-1", **first},
        {"item": "item-2", **group[0]},
        {"item": "item-3", **group[1]},
        {"item": "oak", "title": "Oak"},
    ])
    # The state options include a deliberate duplicate in the declaration.
    # Successful writes/readback are not enough: enum arrays must be unique
    # for the generated schema to conform to the Draft 4 metaschema.
    create_request = create["requestBody"]["content"]["application/json"]["schema"]
    create_response = create["responses"]["201"]["content"]["application/json"]["schema"]
    batch_request = resolve_batch_request(document, batch["requestBody"]["content"]["application/json"]["schema"])
    for schema in (create_request, create_response, batch_request, lookup, collection):
        Draft4Validator.check_schema(schema)
        item = schema["items"] if schema["type"] == "array" else schema
        assert item["properties"]["state"]["enum"] == ["draft", "published"]
    print("Unique declared state enums verified after ordinary POST and readback")
    preview_operation = paths["/catalog/{item}"]["patch"]
    mode = next(p for p in preview_operation["parameters"] if p["name"] == "mode")
    Draft4Validator(mode["schema"]).validate("validate")
    preview = {"title": "Preview only"}
    Draft4Validator(preview_operation["requestBody"]["content"]["application/json"]["schema"]).validate(preview)
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("PATCH", created_location + "?mode=validate", body=json.dumps(preview),
                     headers={"Content-Type": "application/json"})
        with conn.getresponse() as reply:
            assert (reply.version, reply.status) == (11, 200)
            proposed = json.loads(reply.read(4096))
        assert proposed == {**first, **preview}
        Draft4Validator(preview_operation["responses"]["200"]["content"]["application/json"]["schema"]).validate(proposed)
    finally:
        conn.close()
    check_created_item(port, created_location, lookup, {"item": "item-1", **first})
    print("Shared query contract verified preview without persisted mutation")
    filter_fields = paths["/catalog"]["get"]["parameters"]
    assert len(filter_fields) == 1
    param, = filter_fields
    assert (param["name"], param["in"], param["style"], param["explode"], param["required"]) == (
        "title", "query", "form", True, False,
    )
    assert param["schema"] == {"type": "array", "minItems": 1, "maxItems": 3,
                               "items": {"type": "string"}}
    titles = ["Oak", "Pine"]
    Draft4Validator(param["schema"]).validate(titles)
    check_collection(port, collection, [
        {"item": "item-1", **first},
        {"item": "oak", "title": "Oak"},
    ], target="/catalog?" + urlencode([("title", title) for title in titles]))
    form_items = check_form_creation(port, document)
    check_collection(port, collection, [
        {"item": "item-1", **first},
        {"item": "item-2", **group[0]},
        {"item": "item-3", **group[1]},
        {"item": "item-4", **form_items[0]},
        {"item": "item-5", **form_items[1]},
        {"item": "oak", "title": "Oak"},
    ])
    print("Shared JSON object, array and URL-encoded form contracts verified over HTTP with exact readback")


def check_body_limits(port, document):
    """Valid but just-over-limit catalog writes must have documented 413s."""
    paths = document["paths"]
    json_media = "application/json"
    form_media = "application/x-www-form-urlencoded"
    catalog_schema = paths["/catalog"]["get"]["responses"]["200"]["content"][json_media]["schema"]
    original = [{"item": "oak", "title": "Oak"}]
    check_collection(port, catalog_schema, original)

    cases = [
        ("POST", "/catalog", "/catalog", {"title": "Maple"}, None),
        ("PUT", "/catalog/oak", "/catalog/{item}", {"title": "Maple"}, None),
        ("PATCH", "/catalog/oak", "/catalog/{item}", {"title": "Maple"}, None),
        ("POST", "/catalog/batch/import", "/catalog/batch/import",
         [{"title": "Maple"}], document["components"]["schemas"]["CatalogImport"]),
    ]
    for method, target, template, payload, component in cases:
        operation = paths[template][method.lower()]
        schema = component or operation["requestBody"]["content"][json_media]["schema"]
        Draft4Validator(schema).validate(payload)
        encoded = json.dumps(payload).encode()
        for size, message in (
            (2049, "request body too large (limit 2048, got 2049)"),
            (4097, "payload too large"),
        ):
            body = encoded.ljust(size, b" ")
            assert len(body) == size and json.loads(body) == payload
            check_rejected_body(port, method, target, body, operation, json_media, message)
        check_collection(port, catalog_schema, original)

    form = "/catalog/form/create"
    operation = paths[form]["post"]
    title = "Oak" + "a" * (4097 - len("title=Oak&tags=paper"))
    fields = {"title": title, "tags": ["paper"]}
    Draft4Validator(operation["requestBody"]["content"][form_media]["schema"]).validate(fields)
    body = urlencode(fields, doseq=True).encode()
    assert len(body) == 4097
    check_rejected_body(port, "POST", form, body, operation, form_media, "payload too large")
    check_collection(port, catalog_schema, original)

    # The exact JSON byte cap still accepts a schema-valid nonmutating preview.
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        preview = json.dumps({"title": "Maple"}).encode().ljust(2048, b" ")
        conn.request("PATCH", "/catalog/oak?mode=validate", body=preview,
                     headers={"Content-Type": json_media})
        with conn.getresponse() as reply:
            assert reply.status == 200
            actual = json.load(reply)
        patch = paths["/catalog/{item}"]["patch"]
        Draft4Validator(patch["responses"]["200"]["content"][json_media]["schema"]).validate(actual)
        assert actual == {"title": "Maple"}
    finally:
        conn.close()
    check_collection(port, catalog_schema, original)
    print("All five valid over-limit writes returned documented 413s without changing catalog state")


def check_rejected_body(port, method, target, body, operation, media, expected):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        conn.request(method, target, body=body, headers={"Content-Type": media})
        with conn.getresponse() as reply:
            assert reply.status == 413, (target, reply.status)
            assert reply.getheader("Location") is None
            response_media = reply.headers.get_content_type()
            assert response_media == "text/plain"
            actual = reply.read().decode("utf-8")
        assert actual == expected, (target, actual, expected)
        declared = operation["responses"][str(reply.status)]["content"]
        assert set(declared) == {response_media}, (target, declared)
        Draft4Validator(declared[response_media]["schema"]).validate(actual)
        assert declared[response_media]["schema"] == {"type": "string"}
    finally:
        conn.close()


def check(binary, schema_path, *, standard=False, root_contract_only=False, bodyless_only=False, links_only=False, body_limit_only=False):
    binary = str(Path(binary).resolve())
    emitted = subprocess.check_output([binary], timeout=5)
    document = json.loads(emitted)
    if schema_path is not None:
        schema = json.loads(Path(schema_path).read_text(encoding="utf-8"))
        Draft4Validator(schema).validate(document)
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    process = subprocess.Popen(
        [binary, "serve"], env={**os.environ, "SHANHAI_PORT": str(port)},
    )
    try:
        for _ in range(50):
            if process.poll() is not None:
                raise RuntimeError("fixture exited before accepting requests")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    break
            except OSError:
                time.sleep(0.05)
        else:
            raise RuntimeError("fixture did not accept connections")
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
        try:
            conn.request("GET", "/openapi.json")
            response = conn.getresponse()
            assert response.status == 200, response.status
            assert response.getheader("Content-Type").split(";")[0] == "application/json"
            served = response.read()
            tag = response.getheader("ETag")
            assert tag == '"' + hashlib.sha256(served).hexdigest() + '"', tag
            assert served == emitted.removesuffix(b"\n"), "served document differs from stdout"
        finally:
            conn.close()
        if not (root_contract_only or bodyless_only or links_only):
            check_document_not_modified(port, tag)
        assert "/openapi.json" not in document["paths"]
        if standard:
            validator = Path(__file__).resolve().parents[3] / "scripts/ci/openapi_validate.py"
            subprocess.run(
                [sys.executable, "-B", str(validator), "-"],
                input=served, check=True, timeout=15,
            )
        if body_limit_only:
            check_body_limits(port, json.loads(served))
            return
        if links_only:
            check_response_link(port, document["paths"])
            return
        if bodyless_only:
            check_bodyless_action(port, document["paths"])
            return
        if root_contract_only:
            check_root_contracts(port, document)
            check_attachment_upload(port, document["paths"])
            print("Shared multipart metadata and binary attachment verified over HTTP with exact readback")
            return
        check_body_limits(port, json.loads(served))
        paths = document["paths"]
        check_bodyless_missing(port, paths)
        check_allowed_methods(port, "/catalog", paths["/catalog"])
        check_allowed_methods(port, "/catalog/oak", paths["/catalog/{item}"])
        check_lookup_flag_errors(port, paths["/catalog/{item}"]["get"])
        operations = paths["/catalog"]
        assert set(operations) == {"get", "post", "options"}
        item_capture = check_single_segment_capture(port, paths)
        collection = operations["get"]
        assert collection["operationId"] == "listItems" and "requestBody" not in collection
        list_schema = collection["responses"]["200"]["content"]["application/json"]["schema"]
        assert list_schema["type"] == "array"
        assert set(list_schema["items"]["required"]) == {"item", "title"}
        assert list_schema["items"]["properties"]["note"] == {
            "type": "string", "minLength": 2, "maxLength": 3,
        }
        create_request_schema = document["paths"]["/catalog"]["post"]["requestBody"][
            "content"
        ]["application/json"]["schema"]
        assert create_request_schema["properties"]["state"] == {
            "type": "string", "enum": ["draft", "published"],
        }
        assert create_request_schema["properties"]["priority"] == {
            "type": "integer", "minimum": 1, "maximum": 5,
        }
        assert create_request_schema["properties"]["tags"] == {
            "type": "array", "minItems": 1, "maxItems": 2,
            "items": {"type": "string"},
        }
        assert create_request_schema["properties"]["groups"] == {
            "type": "array", "minItems": 1, "maxItems": 2,
            "items": {"type": "array", "items": {}},
        }
        lookup_schema = paths["/catalog/{item}"]["get"]["responses"]["200"][
            "content"
        ]["application/json"]["schema"]
        creation_schema = operations["post"]["responses"]["201"][
            "content"
        ]["application/json"]["schema"]
        for name in ("state", "priority", "tags", "groups", "contributors"):
            rule = create_request_schema["properties"][name]
            for projected in (creation_schema, list_schema["items"], lookup_schema):
                assert projected["properties"][name] == rule, name
        oak = {"item": "oak", "title": "Oak"}
        contributors_schema = create_request_schema["properties"]["contributors"]
        assert contributors_schema == {
            "type": "array", "minItems": 1, "maxItems": 2,
            "items": {
                "type": "object", "required": ["name"], "additionalProperties": False,
                "properties": {
                    "name": {"type": "string"},
                    "role": {"type": "string", "enum": ["editor", "author"]},
                },
            },
        }
        create_payload = {
            "title": "Cedar", "state": "published", "priority": 5, "tags": ["paper", "été"],
            "groups": [["paper", "wood"], []],
            "contributors": [{"name": "Aki", "role": "editor"}, {"name": "Ren"}],
        }
        cedar = {"item": "item-1", **create_payload}
        check_collection(port, list_schema, [oak])
        created_location = None
        typed_patch = {
            "note": "🌿ok", "state": "published", "priority": 5, "tags": ["wood"],
        }
        patch_body = {"title": "Ash", **typed_patch}
        for verb, path, template, payload, expected_status, expected_body in [
            ("POST", "/catalog", "/catalog", create_payload, 201, create_payload),
            ("GET", "/catalog/oak?locale=e%6E", "/catalog/{item}", None, 200, {"item": "oak", "locale": "en", "title": "Oak"}),
            (
                "PATCH", "/catalog/oak", "/catalog/{item}",
                typed_patch, 200, {"title": "Oak", **typed_patch},
            ),
            (
                "PATCH", "/catalog/oak", "/catalog/{item}",
                {"title": "Ash"}, 200, patch_body,
            ),
        ]:
            operation = document["paths"][template][verb.lower()]
            response_schema = operation["responses"][str(expected_status)]["content"][
                "application/json"
            ]["schema"]
            if payload is not None:
                request_schema = operation["requestBody"]["content"]["application/json"]["schema"]
                Draft4Validator(request_schema).validate(payload)
                assert request_schema.get("required", []) == (
                    [] if verb == "PATCH" else ["title"]
                )
                assert response_schema["required"] == ["title"]
                note_schema = {"type": "string", "minLength": 2, "maxLength": 3}
                assert request_schema["properties"]["note"] == (
                    {**note_schema, "nullable": True} if verb == "PATCH" else note_schema
                )
                assert response_schema["properties"]["note"] == note_schema
            if "{item}" in template:
                captures = [p for p in operation["parameters"] if p["in"] == "path"]
                assert len(captures) == 1
                validator = Draft4Validator(captures[0]["schema"])
                assert validator.is_valid("oak") and not validator.is_valid("")
                assert captures == [item_capture]
            if verb == "GET":
                queries = [p for p in operation["parameters"] if p["in"] == "query"]
                assert sorted(queries, key=lambda param: param["name"]) == [
                    {"name": "include_note", "in": "query", "required": False, "schema": {"type": "boolean"}},
                    {"name": "locale", "in": "query", "required": True, "schema": {"type": "string", "minLength": 1}},
                ]
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                kwargs = {} if payload is None else {
                    "body": json.dumps(payload),
                    "headers": {"Content-Type": "Application/JSON; charset=utf-8"},
                }
                conn.request(verb, path, **kwargs)
                reply = conn.getresponse()
                assert reply.status == expected_status, (verb, reply.status)
                assert reply.getheader("Content-Type").split(";", 1)[0] == "application/json"
                actual_body = json.loads(reply.read())
                assert actual_body == expected_body, verb
                Draft4Validator(response_schema).validate(actual_body)
                if verb == "POST":
                    created_location = reply.getheader("Location")
            finally:
                conn.close()
            if verb == "POST":
                check_collection(port, list_schema, [cedar, oak])
        check_collection(port, list_schema, [cedar, {"item": "oak", **patch_body}])
        patch_operation = document["paths"]["/catalog/{item}"]["patch"]
        mode = next(p for p in patch_operation["parameters"] if p["in"] == "query")
        assert mode == {
            "name": "mode", "in": "query", "required": False,
            "schema": {"type": "string", "enum": ["validate"]},
        }
        Draft4Validator(mode["schema"]).validate("validate")
        prospective = {"title": "Preview"}
        Draft4Validator(
            patch_operation["requestBody"]["content"]["application/json"]["schema"]
        ).validate(prospective)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request(
                "PATCH", "/catalog/oak?mode=validate", body=json.dumps(prospective),
                headers={"Content-Type": "application/json"},
            )
            with conn.getresponse() as reply:
                assert reply.status == 200
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                preview = json.loads(reply.read())
            Draft4Validator(
                patch_operation["responses"]["200"]["content"]["application/json"]["schema"]
            ).validate(preview)
            assert preview == {**patch_body, **prospective}, preview
        finally:
            conn.close()
        check_collection(port, list_schema, [cedar, {"item": "oak", **patch_body}])
        # A normal misspelling must not silently discard a requested change.
        for verb, path, template, payload in (
            ("PATCH", "/catalog/oak", "/catalog/{item}", {"titel": "Misspelled"}),
            ("PUT", "/catalog/oak", "/catalog/{item}", {"title": "Maple", "titel": "Misspelled"}),
            ("POST", "/catalog", "/catalog", {"title": "Maple", "titel": "Misspelled"}),
        ):
            operation = document["paths"][template][verb.lower()]
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request(verb, path, body=json.dumps(payload),
                             headers={"Content-Type": "application/json"})
                with conn.getresponse() as reply:
                    assert reply.status == 422, (verb, reply.status)
                    rejected = json.loads(reply.read())
                specific = operation["responses"]["422"]["content"]["application/json"]["schema"]
                Draft4Validator(specific).validate(rejected)
                assert rejected["errors"] == [{"path": "/titel", "code": "unknown_property", "args": {}}]
                schema = operation["requestBody"]["content"]["application/json"]["schema"]
                assert schema["additionalProperties"] is False
                errors = list(Draft4Validator(schema).iter_errors(payload))
                assert [error.validator for error in errors] == ["additionalProperties"]
            finally:
                conn.close()
        check_collection(port, list_schema, [cedar, {"item": "oak", **patch_body}])
        lookup = document["paths"]["/catalog/{item}"]["get"]
        post_201 = document["paths"]["/catalog"]["post"]["responses"]["201"]
        location = post_201["headers"]["Location"]
        assert location == {
            "description": "Relative path of the created catalog item",
            "schema": {"type": "string", "format": "uri-reference"},
        }
        # Draft 4 does not define uri-reference. The exact relative path
        # assertion below applies even without the optional format backend.
        formats = Draft7Validator.FORMAT_CHECKER
        Draft4Validator(location["schema"], format_checker=formats).validate(created_location)
        assert created_location == "/catalog/item-1", created_location
        check_created_item(port, created_location, lookup_schema, cedar)
        assert [p for p in lookup["parameters"] if p["in"] == "header"] == [
            {"name": "X-Catalog-Actor", "in": "header", "required": False,
             "schema": {"type": "string", "minLength": 2, "maxLength": 24}},
        ]
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/catalog/oak?locale=en", headers={"x-catalog-actor": "catalog-demo"})
            reply = conn.getresponse()
            assert reply.status == 200
            actual = json.loads(reply.read())
            assert actual == {"item": "oak", "locale": "en", **patch_body, "actor": "catalog-demo"}, actual
            schema = lookup["responses"]["200"]["content"]["application/json"]["schema"]
            assert schema["properties"]["actor"] == {"type": "string"}
            assert "actor" not in schema["required"]
            assert "note" not in schema["required"]
            validator = Draft4Validator(schema)
            validator.validate(actual)
            assert not validator.is_valid({**actual, "note": "🌿oak"})
            assert not validator.is_valid({**actual, "note": "🌿"})
            assert schema["properties"]["note"] == {
                "type": "string", "minLength": 2, "maxLength": 3,
            }
        finally:
            conn.close()
        actor_parameter = next(p for p in lookup["parameters"] if p["in"] == "header")
        actor_schema = Draft4Validator(actor_parameter["schema"])
        actor_schema.validate("catalog-demo")
        assert not actor_schema.is_valid("x")
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/catalog/oak?locale=en", headers={"x-catalog-actor": "x"})
            with conn.getresponse() as reply:
                assert reply.status == 422
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                rejected_actor = json.loads(reply.read())
            actor_error = lookup["responses"]["422"]["content"]["application/json"]["schema"]
            Draft4Validator(actor_error).validate(rejected_actor)
            assert rejected_actor == {
                "schema_version": 1,
                "errors": [{"path": "/X-Catalog-Actor", "code": "length", "args": {"min": 2, "max": 24}}],
            }, rejected_actor
        finally:
            conn.close()
        put = document["paths"]["/catalog/{item}"]["put"]
        assert put["operationId"] == "replaceItem"
        assert put["parameters"] == [item_capture]
        assert put["requestBody"]["required"] is True
        request_schema = put["requestBody"]["content"]["application/json"]["schema"]
        put_schema = put["responses"]["200"]["content"]["application/json"]["schema"]
        get_schema = lookup["responses"]["200"]["content"]["application/json"]["schema"]
        # Check mathematical integrality from the original decimal token,
        # not a Python float that can also round away the fractional part.
        for token in ("2.00", "20e-1", "2.0000000000000001"):
            value = Decimal(token)
            integral = value == value.to_integral_value()
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request("PUT", "/catalog/oak",
                             body='{"title":"Maple","priority":' + token + '}',
                             headers={"Content-Type": "application/json"})
                reply = conn.getresponse()
                assert reply.status == (200 if integral else 422), (token, reply.status)
                result = json.loads(reply.read(), parse_float=Decimal)
                if integral:
                    assert result == {"title": "Maple", "priority": 2}
                else:
                    issue, = result["errors"]
                    assert issue["path"] == "/priority" and issue["code"] == "type"
            finally:
                conn.close()
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/catalog/oak?locale=en")
            reply = conn.getresponse()
            assert reply.status == 200
            assert json.loads(reply.read(), parse_float=Decimal) == {
                "item": "oak", "locale": "en", "title": "Maple", "priority": 2,
            }
        finally:
            conn.close()
        full_replacement = {
            "title": "Maple", "note": "new", "state": "published",
            "priority": 5, "tags": ["wood", "spring"],
        }
        for replacement in (full_replacement, {"title": "Birch"}):
            Draft4Validator(request_schema).validate(replacement)
            assert request_schema["properties"]["note"] == {
                "type": "string", "minLength": 2, "maxLength": 3,
            }
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request("PUT", "/catalog/oak", body=json.dumps(replacement),
                             headers={"Content-Type": "application/json"})
                with conn.getresponse() as reply:
                    assert reply.status == 200
                    assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                    written = json.loads(reply.read())
                Draft4Validator(put_schema).validate(written)
                assert written == replacement
            finally:
                conn.close()
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request("GET", "/catalog/oak?locale=en")
                with conn.getresponse() as reply:
                    assert reply.status == 200
                    actual = json.loads(reply.read())
                Draft4Validator(get_schema).validate(actual)
                assert actual == {"item": "oak", "locale": "en", **replacement}, actual
            finally:
                conn.close()
            check_collection(port, list_schema, [cedar, {"item": "oak", **replacement}])
        for verb, route, path in [
            ("POST", "/catalog", "/catalog"),
            ("PATCH", "/catalog/{item}", "/catalog/oak"),
            ("PUT", "/catalog/{item}", "/catalog/oak"),
        ]:
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request(
                    verb, path, body='{"title":"Oak"}',
                    headers={"Content-Type": "text/plain"},
                )
                reply = conn.getresponse()
                assert reply.status == 415, (verb, reply.status)
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "text/plain"
                message = reply.read().decode("utf-8")
                assert message == "Expected application/json"
                operation = document["paths"][route][verb.lower()]
                response = operation["responses"]["415"]
                assert response["description"] == "Unsupported media type"
                schema = response["content"]["text/plain"]["schema"]
                assert schema == {"type": "string"}
                Draft4Validator(schema).validate(message)
            finally:
                conn.close()

        # The body is required. An empty submission fails JSON decoding
        # before the distinct 422 validation of a well-formed JSON object.
        for verb, path, template in (
            ("POST", "/catalog", "/catalog"),
            ("PATCH", "/catalog/oak", "/catalog/{item}"),
            ("PUT", "/catalog/oak", "/catalog/{item}"),
        ):
            operation = document["paths"][template][verb.lower()]
            assert operation["requestBody"]["required"] is True
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request(verb, path, body=b"", headers={"Content-Type": "application/json"})
                reply = conn.getresponse()
                assert reply.status == 400, (verb, reply.status)
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "text/plain"
                message = reply.read().decode("utf-8")
                assert message == "body is not valid JSON"
                response = operation["responses"]["400"]
                assert response["description"] == "Invalid JSON body"
                schema = response["content"]["text/plain"]["schema"]
                assert schema == {"type": "string"}
                Draft4Validator(schema).validate(message)
            finally:
                conn.close()

        rejected_response = document["paths"]["/catalog"]["post"]["responses"]["422"]
        assert "Location" not in rejected_response.get("headers", {})
        rejected_schema = rejected_response["content"]["application/json"]["schema"]
        assert set(rejected_schema["required"]) == {"schema_version", "errors"}
        validator = Draft4Validator(rejected_schema)
        assert rejected_schema["properties"]["schema_version"] == {"type": "integer", "enum": [1]}
        violation_shape = rejected_schema["properties"]["errors"]["items"]
        assert set(violation_shape["required"]) == {"path", "code", "args"}
        assert violation_shape["properties"]["message"] == {"type": "string"}
        neutral = {"path": "/title", "code": "missing", "args": {}}
        assert validator.is_valid({"schema_version": 1, "errors": [neutral]})
        assert validator.is_valid({
            "schema_version": 1, "errors": [{**neutral, "message": "Title is required"}],
        })
        assert not validator.is_valid({"schema_version": 2, "errors": [neutral]})
        assert not validator.is_valid({
            "schema_version": 1, "errors": [{"code": "missing", "args": {}}],
        })
        single = document["paths"]["/catalog/{item}"]
        for method in ("get", "patch", "put"):
            assert single[method]["responses"]["422"]["content"]["application/json"]["schema"] == rejected_schema
        patch = single["patch"]
        request_schema = patch["requestBody"]["content"]["application/json"]["schema"]
        put_request_schema = put["requestBody"]["content"]["application/json"]["schema"]
        note_only = {"note": "new"}
        Draft4Validator(request_schema).validate(note_only)
        put_errors = list(Draft4Validator(put_request_schema).iter_errors(note_only))
        assert [(list(error.path), error.validator) for error in put_errors] == [
            ([], "required"),
        ]
        assert put_request_schema["required"] == ["title"]

        for verb, path, operation, payload in (
            ("POST", "/catalog", operations["post"], {}),
            ("PUT", "/catalog/oak", put, note_only),
        ):
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request(verb, path, body=json.dumps(payload),
                             headers={"Content-Type": "application/json"})
                with conn.getresponse() as reply:
                    assert reply.status == 422, (verb, reply.status)
                    assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                    assert reply.getheader("Location") is None
                    rejected = json.loads(reply.read())
                specific = operation["responses"]["422"]["content"]["application/json"]["schema"]
                Draft4Validator(specific).validate(rejected)
                assert rejected["schema_version"] == 1 and len(rejected["errors"]) == 1
                violation = rejected["errors"][0]
                assert (violation["path"], violation["code"], violation["args"]) == (
                    "/title", "missing", {},
                ), (verb, violation)
            finally:
                conn.close()
        # The rejected full replacement cannot change the existing item or add
        # its note. The earlier rejected POST cannot add a collection member.
        check_collection(port, list_schema, [cedar, {"item": "oak", "title": "Birch"}])

        for payload, path_parts, validator_name, path in (
            ({"title": "Cedar", "state": "invalid"}, ["state"], "enum", "/state"),
            ({"title": "Cedar", "priority": 2.5}, ["priority"], "type", "/priority"),
            ({"title": "Cedar", "tags": []}, ["tags"], "minItems", "/tags"),
            ({"title": "Cedar", "tags": ["a", 2]}, ["tags", 1], "type", "/tags/1"),
        ):
            errors = list(Draft4Validator(create_request_schema).iter_errors(payload))
            assert [
                (list(error.absolute_path), error.validator) for error in errors
            ] == [(path_parts, validator_name)], (payload, errors)
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request(
                    "POST", "/catalog", body=json.dumps(payload),
                    headers={"Content-Type": "application/json"},
                )
                reply = conn.getresponse()
                assert reply.status == 422, (payload, reply.status)
                outcome = json.loads(reply.read())
                assert outcome["schema_version"] == 1
                assert outcome["errors"], outcome
                assert outcome["errors"][0]["path"] == path, (payload, outcome)
            finally:
                conn.close()
        too_long = {"note": "🌿oak"}
        errors = list(Draft4Validator(request_schema).iter_errors(too_long))
        assert [(list(error.path), error.validator) for error in errors] == [
            (["note"], "maxLength"),
        ]
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request(
                "PATCH", "/catalog/oak", body=json.dumps(too_long),
                headers={"Content-Type": "application/json"},
            )
            reply = conn.getresponse()
            assert reply.status == 422
            assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
            outcome = json.loads(reply.read())
            assert outcome["schema_version"] == 1 and len(outcome["errors"]) == 1
            violation = outcome["errors"][0]
            assert (violation["path"], violation["code"], violation["args"]) == (
                "/note", "length", {"min": 2, "max": 3},
            ), violation
            response_schema = patch["responses"]["422"]["content"]["application/json"]["schema"]
            Draft4Validator(response_schema).validate(outcome)
        finally:
            conn.close()

        lookup = document["paths"]["/catalog/{item}"]["get"]
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("GET", "/catalog/oak?locale=en")
            with conn.getresponse() as reply:
                assert reply.status == 200
                preserved = json.loads(reply.read())
            Draft4Validator(get_schema).validate(preserved)
            assert preserved == {"item": "oak", "locale": "en", "title": "Birch"}, preserved
        finally:
            conn.close()
        locale_parameter = next(
            p for p in lookup["parameters"] if p["in"] == "query" and p["name"] == "locale"
        )
        locale_schema = Draft4Validator(locale_parameter["schema"])
        assert locale_schema.is_valid("en") and not locale_schema.is_valid("")
        for target in ("/catalog/oak?locale=", "/catalog/oak"):
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                conn.request("GET", target)
                reply = conn.getresponse()
                assert reply.status == 422, (target, reply.status)
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                outcome = json.loads(reply.read())
                schema = lookup["responses"]["422"]["content"]["application/json"]["schema"]
                Draft4Validator(schema).validate(outcome)
                assert set(schema["required"]) == {"schema_version", "errors"}
                assert outcome["schema_version"] == 1 and len(outcome["errors"]) == 1
                violation = outcome["errors"][0]
                expected = "length" if target.endswith("locale=") else "missing"
                assert (violation["path"], violation["code"]) == ("/locale", expected), violation
            finally:
                conn.close()

        head = document["paths"]["/catalog/{item}"]["head"]
        assert head["operationId"] == "headItem"
        assert head["parameters"] == [item_capture]
        check_head(port, 202, 6)
        item_not_found = {
            "description": "Item not found",
            "content": {"text/plain": {"schema": {"type": "string"}}},
        }
        delete = document["paths"]["/catalog/{item}"]["delete"]
        assert "requestBody" not in delete
        assert delete["responses"]["404"] == item_not_found
        removed = delete["responses"]["204"]
        assert removed["description"] == "Item deleted" and "content" not in removed
        link = removed.get("links", {}).get("listRemainingItems")
        assert link == {
            "operationId": "listItems",
            "description": "Read the catalog after deletion",
        }, link
        matches = [
            (target, verb, operation)
            for target, operations in paths.items()
            for verb, operation in operations.items()
            if isinstance(operation, dict) and operation.get("operationId") == link["operationId"]
        ]
        assert [(target, verb) for target, verb, _ in matches] == [("/catalog", "get")], matches
        (refresh_path, _, refresh), = matches
        refresh_schema = refresh["responses"]["200"]["content"]["application/json"]["schema"]
        check_delete(port, "/catalog/oak")
        check_head(port, 404, len(b"Item not found"))
        check_collection(port, refresh_schema, [cedar], target=refresh_path)
        assert head["responses"] == {
            "202": {"description": "Lookup queued"},
            "404": {"description": "Item not found"},
        }
        for verb, target, payload in (
            ("DELETE", "/catalog/oak", None),
            ("GET", "/catalog/oak?locale=en", None),
            ("PATCH", "/catalog/oak", patch_body),
            ("PUT", "/catalog/oak", {"title": "Missing"}),
        ):
            operation = document["paths"]["/catalog/{item}"][verb.lower()]
            contract = operation["responses"]["404"]
            assert contract == item_not_found, (verb, contract)
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            try:
                kwargs = {} if payload is None else {
                    "body": json.dumps(payload),
                    "headers": {"Content-Type": "application/json"},
                }
                conn.request(verb, target, **kwargs)
                with conn.getresponse() as reply:
                    assert reply.status == 404, (verb, reply.status)
                    media_type = reply.getheader("Content-Type", "").split(";", 1)[0]
                    body = reply.read().decode("utf-8", errors="strict")
                assert media_type == "text/plain", (verb, media_type)
                Draft4Validator(contract["content"][media_type]["schema"]).validate(body)
                assert body == "Item not found", (verb, body)
            finally:
                conn.close()
        # Failed writes and deletion of another item must neither consume a
        # fixture ID nor make a later successful create alias an earlier item.
        second_payload = {"title": "Elm", "state": "draft", "priority": 1, "tags": ["wood"]}
        Draft4Validator(create_request_schema).validate(second_payload)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("POST", "/catalog", body=json.dumps(second_payload),
                         headers={"Content-Type": "application/json"})
            with conn.getresponse() as reply:
                assert reply.status == 201, reply.status
                assert reply.getheader("Content-Type", "").split(";", 1)[0] == "application/json"
                new_location = reply.getheader("Location")
                result = json.loads(reply.read())
        finally:
            conn.close()
        Draft4Validator(creation_schema).validate(result)
        assert result == second_payload, result
        Draft4Validator(location["schema"], format_checker=formats).validate(new_location)
        assert new_location != created_location, (new_location, created_location)
        assert new_location == "/catalog/item-2", new_location
        elm = {"item": "item-2", **second_payload}
        check_created_item(port, created_location, lookup_schema, cedar)
        check_created_item(port, new_location, lookup_schema, elm)
        check_collection(port, list_schema, [cedar, elm])
        check_delete(port, created_location)
        check_collection(port, refresh_schema, [elm], target=refresh_path)
        check_delete(port, new_location)
        check_collection(port, refresh_schema, [], target=refresh_path)
        batch_path = "/catalog/batch/import"
        check_allowed_methods(port, batch_path, paths[batch_path])
        batch = paths[batch_path]["post"]
        assert batch["operationId"] == "createBatch"
        request = batch["requestBody"]
        assert request["required"] is True
        schema = resolve_batch_request(document, request["content"]["application/json"]["schema"])
        assert schema == {
            "type": "array", "minItems": 1, "maxItems": 4, "items": create_request_schema,
        }, schema
        payload = [{"title": "Ash"}, {"title": "Beech", "priority": 3}]
        Draft4Validator(schema).validate(payload)
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("POST", batch_path, body=json.dumps(payload),
                         headers={"Content-Type": "application/json"})
            with conn.getresponse() as reply:
                assert reply.status == 201, reply.status
                media = reply.getheader("Content-Type", "").split(";", 1)[0]
                receipt = reply.read().decode("utf-8", errors="strict")
        finally:
            conn.close()
        assert media == "text/plain"
        Draft4Validator(batch["responses"]["201"]["content"][media]["schema"]).validate(receipt)
        assert receipt == "Created 2 items", receipt
        check_collection(port, list_schema, [
            {"item": "item-3", **payload[0]}, {"item": "item-4", **payload[1]},
        ])
        form_items = check_form_creation(port, document)
        check_collection(port, list_schema, [
            {"item": "item-3", **payload[0]}, {"item": "item-4", **payload[1]},
            {"item": "item-5", **form_items[0]}, {"item": "item-6", **form_items[1]},
        ])
        check_attachment_upload(port, paths)
        print("OpenAPI and live OPTIONS/Allow, collection GET (including empty), distinct POST creation/readback, array batch POST and URL-encoded form and multipart attachment readback, GET, HEAD, partial PATCH, PUT replacement/readback, and DELETE passed")
    finally:
        process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def check_response_link(port, paths):
    response = paths["/catalog/{item}"]["delete"]["responses"]["204"]
    assert "content" not in response
    link = response["links"]["listRemainingItems"]
    assert link["operationId"] == "listItems"
    (path, verb, operation), = [
        (target, method, operation)
        for target, methods in paths.items()
        for method, operation in methods.items()
        if isinstance(operation, dict) and operation.get("operationId") == link["operationId"]
    ]
    assert (path, verb) == ("/catalog", "get")
    schema = operation["responses"]["200"]["content"]["application/json"]["schema"]
    check_collection(port, schema, [{"item": "oak", "title": "Oak"}], target=path)
    check_delete(port, "/catalog/oak")
    check_collection(port, schema, [], target=path)
    print("OpenAPI response link resolved to the live refreshed collection after DELETE")


def check_bodyless_missing(port, paths):
    operation = paths["/catalog/{item}/capitalize"]["post"]
    assert operation["operationId"] == "capitalizeItem"
    assert "requestBody" not in operation
    assert "204" in operation["responses"] and "content" not in operation["responses"]["204"]
    capture, = [parameter for parameter in operation["parameters"] if parameter["in"] == "path"]
    Draft4Validator(capture["schema"]).validate("cedar")
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        conn.request("POST", "/catalog/cedar/capitalize")
        with conn.getresponse() as response:
            assert response.status == 404
            assert response.headers.get_content_type() == "text/plain"
            assert response.getheader("Location") is None
            message = response.read().decode("utf-8")
        assert message == "Item not found"
        media = operation["responses"]["404"]["content"]
        assert set(media) == {"text/plain"}
        schema = media["text/plain"]["schema"]
        assert schema == {"type": "string"}
        Draft4Validator(schema).validate(message)
    finally:
        conn.close()
    collection = paths["/catalog"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    check_collection(port, collection, [{"item": "oak", "title": "Oak"}])


def check_bodyless_action(port, paths):
    check_bodyless_missing(port, paths)
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        conn.request("POST", "/catalog/oak/capitalize")
        response = conn.getresponse()
        assert (response.version, response.status, response.read(32)) == (11, 204, b"")
        conn.request("GET", "/catalog/oak?locale=en")
        response = conn.getresponse()
        assert response.status == 200
        actual = json.loads(response.read(4096))
        lookup = paths["/catalog/{item}"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
        Draft4Validator(lookup).validate(actual)
        assert actual == {"item": "oak", "locale": "en", "title": "OAK"}
    finally:
        conn.close()
    collection = paths["/catalog"]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    check_collection(port, collection, [{"item": "oak", "title": "OAK"}])
    print("OpenAPI bodyless POST: documented 404 and unchanged collection; 204 without requestBody and exact persisted title readback")


def check_attachment_upload(port, paths):
    path = "/catalog/attachments"
    operation = paths[path]["post"]
    request_schema = operation["requestBody"]["content"]["multipart/form-data"]["schema"]
    assert operation["requestBody"]["required"] is True
    assert set(request_schema["required"]) == {"title", "file"}
    assert request_schema["additionalProperties"] is False
    assert request_schema["properties"]["file"] == {"type": "string", "format": "binary"}
    metadata_path = path + "/current/metadata"
    metadata_schema = paths[metadata_path]["get"]["responses"]["200"]["content"]["application/json"]["schema"]
    assert request_schema["properties"]["title"] == metadata_schema["properties"]["title"]
    expected_path = path + "/current"
    assert paths[expected_path]["get"]["responses"]["200"]["content"]["application/octet-stream"]["schema"] == {
        "type": "string", "format": "binary",
    }
    boundary = b"shanhai-catalog-attachment"
    for status, title, blob in [
        (201, "Café & Tea", b"\x00catalog\xff\n"),
        (200, "Édition 2", b"updated\x00bytes"),
    ]:
        body = (
            b"--" + boundary + b'\r\nContent-Disposition: form-data; name="title"\r\n'
            b"Content-Type: text/plain; charset=utf-8\r\n\r\n" + title.encode("utf-8") +
            b"\r\n--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; filename="sample.bin"\r\n'
            b"Content-Type: application/octet-stream\r\n\r\n" + blob + b"\r\n--" + boundary + b"--\r\n"
        )
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            conn.request("POST", path, body=body, headers={
                "Content-Type": "multipart/form-data; boundary=" + boundary.decode("ascii"),
            })
            with conn.getresponse() as reply:
                assert reply.status == status, reply.status
                receipt = json.loads(reply.read())
                location = reply.getheader("Location")
            declared = operation["responses"][str(status)]
            Draft4Validator(declared["content"]["application/json"]["schema"]).validate(receipt)
            assert receipt == {"title": title}
            if status == 201:
                assert location == expected_path
                Draft4Validator(
                    declared["headers"]["Location"]["schema"],
                    format_checker=Draft4Validator.FORMAT_CHECKER,
                ).validate(location)
            conn.request("GET", expected_path)
            with conn.getresponse() as reply:
                assert reply.status == 200
                assert reply.getheader("Content-Type") == "application/octet-stream"
                assert reply.read() == blob
            conn.request("GET", metadata_path)
            with conn.getresponse() as reply:
                assert reply.status == 200
                assert reply.getheader("Content-Type") == "application/json"
                metadata = json.loads(reply.read())
            Draft4Validator(metadata_schema).validate(metadata)
            assert metadata == {"title": title}
        finally:
            conn.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary")
    parser.add_argument("schema_path", nargs="?")
    parser.add_argument("--body-limit-only", action="store_true",
                        help="verify the live 413 contracts and unchanged catalog state")
    parser.add_argument(
        "--standard", action="store_true",
        help="also validate the live HTTP document with openapi-spec-validator==0.7.1",
    )
    parser.add_argument("--root-contract-only", action="store_true",
                        help="verify ordinary object and array writes and their persisted readback")
    parser.add_argument("--bodyless-only", action="store_true", help="verify one bodyless command and readback")
    parser.add_argument("--links-only", action="store_true", help="verify one live response link and readback")
    args = parser.parse_args()
    if not args.schema_path and not (args.body_limit_only or args.bodyless_only):
        parser.error("schema_path is required unless --body-limit-only or --bodyless-only is selected")
    check(args.binary, args.schema_path, standard=args.standard, root_contract_only=args.root_contract_only, bodyless_only=args.bodyless_only, links_only=args.links_only, body_limit_only=args.body_limit_only)
