#!/usr/bin/env python3
"""Verify decoded HTTP/3 responses, streaming and flow control using aioquic or curl.

Requires aioquic, the openssl command, and SHANHAI_QUICHE_LIB pointing to libquiche.
Run from the repository root after building the release example.
"""
import argparse
import asyncio
from email.message import EmailMessage
from email.policy import SMTP
import hashlib
from importlib.metadata import version
import json
import os
import platform
from pathlib import Path
import socket
import ssl
from statistics import median
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlencode

from client_default_loopback import make_fixtures

HOST = "127.0.0.1"
SERVER_NAME = "localhost"
TIMEOUT = 10
PACED_SAMPLES = 12
PACED_SPACING_NS = 50_000_000
USER_ID_PATHS = ("/users/Caf%C3%A9%20Nord", "/users/Caf%c3%a9%20Nord")


def free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((HOST, 0))
        return sock.getsockname()[1]


def verify(path, headers, body, *, expected_id="7"):
    # Never accept a string found somewhere in a raw QUIC stream: HTTP/3
    # control frames and QPACK header bytes are not response content.
    statuses = [v for k, v in headers if k == b":status"]
    if statuses != [b"200"]:
        raise ValueError(f"{path}: expected one :status 200, got {statuses!r}")
    media = dict(headers).get(b"content-type", b"").split(b";", 1)[0].strip().lower()
    if path == "/":
        if media != b"text/plain" or body != b"hello over h3":
            raise ValueError(f"{path}: unexpected {media!r} response {body!r}")
    else:
        expected = {"id": expected_id, "greeting": "welcome over QUIC"}
        if media != b"application/json" or json.loads(body) != expected:
            raise ValueError(f"{path}: unexpected {media!r} response {body!r}")
    print(f"h3 GET {path} -> 200 {body!r}")


def make_attachment_form(title, filename, payload):
    message = EmailMessage(policy=SMTP)
    message.set_type("multipart/form-data")
    message.set_boundary("shanhai-catalog-attachment")
    fields = (
        ("title", title.encode("utf-8"), "text", "plain", None),
        ("attachment", payload, "application", "octet-stream", filename),
    )
    for name, value, major, minor, name_hint in fields:
        part = EmailMessage(policy=SMTP)
        part.set_content(value, maintype=major, subtype=minor, cte="binary")
        del part["Content-Transfer-Encoding"]
        del part["MIME-Version"]
        attrs = {"name": name}
        if name_hint is not None:
            attrs["filename"] = name_hint
        part.add_header("Content-Disposition", "form-data", **attrs)
        message.attach(part)
    _, body = message.as_bytes().split(b"\r\n\r\n", 1)
    return message["Content-Type"].encode("ascii"), body


async def paced_get(client):
    """Measure sequential warmed HTTP/3 GETs, never running two in parallel."""
    previous = None
    spacing = []
    elapsed = []
    streams = []
    for sample in range(PACED_SAMPLES + 1):
        if previous is not None:
            while (remaining := previous + PACED_SPACING_NS - time.monotonic_ns()) > 0:
                await asyncio.sleep(remaining / 1e9)
        started = time.monotonic_ns()
        stream = client.request("/")
        headers, body = await client.read(stream)
        complete = time.monotonic_ns()
        streams.append(stream)
        if previous is not None:
            gap = started - previous
            if gap < PACED_SPACING_NS or complete < started:
                raise ValueError("paced HTTP/3 clock invariant failed")
            spacing.append(gap)
        previous = started
        verify("/", headers, body)
        if sample != 0:
            elapsed.append(complete - started)
    if streams != list(range(0, 4 * (PACED_SAMPLES + 1), 4)):
        raise ValueError("expected successive streams on one HTTP/3 connection")
    return {
        "mode": "paced-http3-get", "sessions": 1, "warmup": 1, "samples": len(elapsed),
        "requested_spacing_ms": PACED_SPACING_NS / 1e6,
        "min_observed_spacing_ms": round(min(spacing) / 1e6, 3),
        "response_complete_ms": {
            "median": round(median(elapsed) / 1e6, 3),
            "max": round(max(elapsed) / 1e6, 3),
        },
    }


async def check_http3(port, ca_file, *, root_only=False, grouped_response_only=False, preferences_only=False, get_only=False, sse_only=False, assets_only=False,
                      form_only=False, attachment_only=False, paced_only=False,
                      upload_barrier=None, upload_receipt_observer=None, multipart_barrier=None,
                      streamed_comparison_only=False, streamed_comparison_one=False, server_name=SERVER_NAME,
                      host_label=None, drain_release=None, expect_continue_only=False,
                      paired_drain_release=None, paired_drain_report=b"catalog report complete",
                      checked_host_alt_svc=None, host_limit_only=False):
    # Keep the explicit skip path usable even without the optional client.
    from aioquic.asyncio import connect
    from aioquic.asyncio.protocol import QuicConnectionProtocol
    from aioquic.h3.connection import H3Connection
    from aioquic.h3.events import DataReceived, HeadersReceived
    from aioquic.quic.configuration import QuicConfiguration
    from aioquic.quic.events import ConnectionTerminated, StopSendingReceived, StreamReset

    class Client(QuicConnectionProtocol):
        def __init__(self, quic, **kwargs):
            super().__init__(quic, **kwargs)
            self.http = H3Connection(quic)
            self.events = {}
            self.finished = []
            self.stopped = set()
            self.stopped_before_fin = set()

        def quic_event_received(self, event):
            if isinstance(event, StopSendingReceived):
                self.stopped.add(event.stream_id)
            if isinstance(event, ConnectionTerminated):
                for queue in self.events.values():
                    queue.put_nowait(event)
                return
            if isinstance(event, StreamReset) and event.stream_id in self.events:
                self.events[event.stream_id].put_nowait(event)
                return
            for item in self.http.handle_event(event):
                if isinstance(item, (HeadersReceived, DataReceived)) and item.stream_id in self.events:
                    if item.stream_ended:
                        self.finished.append(item.stream_id)
                        if item.stream_id in self.stopped:
                            self.stopped_before_fin.add(item.stream_id)
                    self.events[item.stream_id].put_nowait(item)

        def request(self, path, *, method=b"GET", fields=(), data=None, trailers=(),
                    stream_id=None, defer_body=False):
            sid = self._quic.get_next_available_stream_id() if stream_id is None else stream_id
            self.events[sid] = asyncio.Queue()
            headers = [
                (b":method", method),
                (b":scheme", b"https"),
                (b":authority", f"{server_name}:{port}".encode()),
                (b":path", path.encode()),
                *fields,
            ]
            if data is not None:
                headers.append((b"content-length", str(len(data)).encode()))
            self.http.send_headers(sid, headers, end_stream=data is None and not trailers and not defer_body)
            if data is not None:
                self.http.send_data(sid, data, end_stream=not trailers)
            if trailers:
                self.http.send_headers(sid, list(trailers), end_stream=True)
            self.transmit()
            return sid

        def start_upload_proof(self, path, prefix, length,
                               content_type=b"application/x-www-form-urlencoded"):
            sid = self._quic.get_next_available_stream_id()
            self.events[sid] = asyncio.Queue()
            headers = [
                (b":method", b"POST"), (b":scheme", b"https"),
                (b":authority", f"{server_name}:{port}".encode()),
                (b":path", path),
                (b"content-type", content_type),
            ]
            if length is not None:
                headers.append((b"content-length", str(length).encode()))
            self.http.send_headers(sid, headers, end_stream=False)
            self.http.send_data(sid, prefix, end_stream=False)
            self.transmit()
            return sid

        async def read(self, sid, *, first_event=None, status=b"200"):
            headers = []
            body = bytearray()
            while True:
                item = await self.events[sid].get()
                if isinstance(item, HeadersReceived):
                    headers.extend(item.headers)
                elif isinstance(item, DataReceived):
                    body.extend(item.data)
                    if first_event is not None and b"\n\n" in body:
                        first_event.set()
                else:
                    raise ConnectionError(f"stream {sid} ended early: {item!r}")
                if item.stream_ended:
                    del self.events[sid]
                    actual = [v for k, v in headers if k == b":status"]
                    if actual != [status]:
                        raise ValueError(f"stream {sid}: expected {status!r}, got {actual!r}")
                    if b"date" not in dict(headers):
                        raise ValueError(f"stream {sid}: missing Date")
                    return headers, bytes(body)

    async def check_sse_replay(client):
        sid = client.request("/events", fields=[(b"last-event-id", b"1")])
        headers, body = await client.read(sid)
        if dict(headers).get(b"content-type") != b"text/event-stream" or body != (
            b"id: 2\ndata: done\n\n"
        ):
            raise ValueError("SSE replay did not resume after event 1")
        sid = client.request("/events", fields=[(b"last-event-id", b"2")])
        _, body = await client.read(sid, status=b"204")
        if body:
            raise ValueError("caught-up SSE response was not empty")
        verify("/", *await client.read(client.request("/")))
        print("h3 SSE replay, caught-up 204 and subsequent GET: ok")

    async def check_grouped_response(client):
        sid = client.request("/grouped-response")
        headers, body = await client.read(sid)
        media = dict(headers).get(b"content-type", b"").split(b";", 1)[0].strip().lower()
        if (dict(headers).get(b"content-length") != b"11"
                or media != b"text/plain"
                or body not in (b"apple\npear\n", b"pear\napple\n")):
            raise ValueError("grouped response did not deliver each complete write")
        print("h3 grouped response: both complete writes and exact declared length")

    async def check_preferences(client):
        first = client.request("/preferences/defaults")
        headers, body = await client.read(first)
        cookies = [value for name, value in headers if name == b"set-cookie"]
        if body != b"preferences initialized" or cookies != [
            b"lang=zh; Path=/preferences", b"theme=dark; Path=/preferences",
        ]:
            raise ValueError("preference cookies must be separate response fields")
        # Send only the ordinary preference pairs, split across two Cookie fields.
        fields = [(b"cookie", value.split(b";", 1)[0]) for value in cookies]
        second = client.request("/preferences", fields=fields)
        headers, body = await client.read(second)
        if body != b"lang=zh; theme=dark":
            raise ValueError("application did not receive both preference cookies")
        if second != first + 4 or client.finished[-2:] != [first, second]:
            raise ValueError("expected two completed sequential streams on the same connection")
        print("h3 preference cookies: separate Set-Cookie and split Cookie fields verified on two sequential streams")

    async def check_asset(client):
        path = "/assets/guide.txt"
        expected = b"Shanhai HTTP/3 asset\n"
        headers, body = await client.read(client.request(path))
        fields = dict(headers)
        tag = fields.get(b"etag", b"")
        if body != expected or not tag.startswith(b'"') or not tag.endswith(b'"'):
            raise ValueError("asset GET did not return the exact bytes and a strong ETag")
        length = str(len(expected)).encode()
        partial = client.request(path, fields=[(b"range", b"bytes=0-6"), (b"if-range", tag)])
        head, body = await client.read(partial, status=b"206")
        if body != b"Shanhai" or dict(head).get(b"content-range") != b"bytes 0-6/" + length:
            raise ValueError("asset range did not return the requested bytes")
        suffix = client.request(path, fields=[(b"range", b"bytes=-6"), (b"if-range", tag)])
        head, body = await client.read(suffix, status=b"206")
        if body != b"asset\n":
            raise ValueError("asset suffix range did not return the requested tail")
        for name, value in (
            (b"content-range", b"bytes 15-20/21"),
            (b"content-length", b"6"),
            (b"etag", tag),
        ):
            if [actual for key, actual in head if key == name] != [value]:
                raise ValueError(f"asset suffix range has unexpected {name!r}: {head!r}")
        old_tag = b'"older-guide"'
        if old_tag == tag:
            raise ValueError("stale If-Range test requires a different ETag")
        stale = client.request(path, fields=[(b"range", b"bytes=0-6"), (b"if-range", old_tag)])
        head, body = await client.read(stale)
        fields = dict(head)
        if (body != expected or fields.get(b"etag") != tag or
                fields.get(b"content-length") != length or b"content-range" in fields):
            raise ValueError("stale If-Range did not return the full current representation")
        unchanged = client.request(path, fields=[(b"if-none-match", tag)])
        head, body = await client.read(unchanged, status=b"304")
        if body or dict(head).get(b"etag") != tag:
            raise ValueError("asset 304 did not retain the ETag or was not empty")
        print("h3 asset GET, bounded and suffix ranges, stale If-Range, and 304: ok")

    cfg = QuicConfiguration(
        is_client=True,
        alpn_protocols=["h3"],
        verify_mode=ssl.CERT_REQUIRED,
        cafile=str(ca_file),
        server_name=server_name,
        max_stream_data=8192,  # A normal binary echo needs multiple flow-control updates.
        idle_timeout=5,
    )
    async with connect(HOST, port, configuration=cfg, create_protocol=Client) as client:
        if paired_drain_release is not None:
            sid = client.request("/_fixture/drain")
            await paired_drain_release(client.http, sid)
            head, report = await client.read(sid)
            if report != paired_drain_report or client.finished != [sid] or b"alt-svc" in dict(head):
                raise ValueError("combined listener did not finish its admitted HTTP/3 report")
            return
        if drain_release is not None:
            lower = client._quic.get_next_available_stream_id()
            # Reserve an ordinary local bidirectional stream without sending
            # its HTTP headers yet. The higher request opens both QUIC IDs.
            client._quic.send_stream_data(lower, b"", end_stream=False)
            higher = client.request("/_fixture/drain")
            if (lower, higher) != (0, 4):
                raise ValueError("unexpected ordinary H3 request stream allocation")
            await drain_release(
                client.http, higher, lambda: client.request("/_fixture/drain", stream_id=lower)
            )
            for sid in (higher, lower):
                _, report = await client.read(sid)
                if report != b"catalog report complete":
                    raise ValueError("admitted report did not return the exact response")
            if sorted(client.finished) != [lower, higher]:
                raise ValueError("both admitted reports must finish exactly once")
            return
        if host_limit_only:
            # One legitimate catalog note, with or without its final period.
            # The route explicitly caps streamed request bodies at 64 bytes.
            note = b"Weekend reading list: coastal plants, field notes, and oak trees."
            assert host_label is not None and len(note) == 65
            async def catalog(expected_count):
                headers, body = await client.read(client.request("/catalog"))
                if (body != host_label or dict(headers).get(b"x-wire-protocol") != b"HTTP/3"
                        or dict(headers).get(b"x-catalog-receipts") != str(expected_count).encode()):
                    raise ValueError(f"unexpected selected-host catalog: {headers!r}, {body!r}")

            await catalog(0)
            sid = client.request("/catalog", method=b"POST", data=note[:-1])
            headers, receipt = await client.read(sid)
            if receipt != host_label + b":" + note[:-1] or dict(headers).get(b"x-wire-protocol") != b"HTTP/3":
                raise ValueError("exact-limit host upload did not return its receipt")
            sid = client.request("/catalog", method=b"POST", data=note)
            _, body = await client.read(sid, status=b"413")
            if body:
                raise ValueError("over-cap upload must not return a receipt")
            await catalog(1)
            if client.finished != [0, 4, 8, 12]:
                raise ValueError(f"expected four completed same-connection streams: {client.finished!r}")
            print(f"{server_name}: exact 64-byte POST 200, 65-byte POST 413, unchanged receipt count")
            return
        if host_label is not None:
            catalog_headers, catalog = await client.read(client.request("/catalog"))
            receipt_headers, receipt = await client.read(client.request("/catalog", method=b"POST", data=b"Oak"))
            if catalog != host_label or receipt != host_label + b":Oak":
                raise ValueError(f"{server_name}: the selected app did not serve both routes")
            if any(dict(fields).get(b"x-wire-protocol") != b"HTTP/3"
                   for fields in (catalog_headers, receipt_headers)):
                raise ValueError(f"{server_name}: application did not observe HTTP/3")
            if checked_host_alt_svc is not None:
                catalog_alt_svc = [value for name, value in catalog_headers if name == b"alt-svc"]
                if catalog_alt_svc != checked_host_alt_svc or b"alt-svc" in dict(receipt_headers):
                    raise ValueError(f"{server_name}: unexpected H3 alternative service")
            print(f"verified {server_name} H3 buffered GET and streaming POST: {host_label!r}")
            return
        if expect_continue_only:
            form = urlencode([("item", "Café"), ("item", "Oak")]).encode("ascii")
            for path, content_type, payload, declare_length in [
                ("/catalog/streamed-comparison", b"application/x-www-form-urlencoded", form, True),
                ("/catalog/streamed-comparison", b"application/x-www-form-urlencoded", form, False),
                ("/echo", b"application/octet-stream", b"catalog attachment", True),
            ]:
                fields = [(b"content-type", content_type), (b"expect", b"100-continue")]
                if declare_length:
                    fields.append((b"content-length", str(len(payload)).encode()))
                sid = client.request(
                    path, method=b"POST", fields=fields, defer_body=True,
                )
                interim = await client.events[sid].get()
                if (not isinstance(interim, HeadersReceived) or interim.stream_ended
                        or [v for k, v in interim.headers if k == b":status"] != [b"100"]):
                    raise ValueError(f"{path}: expected separate 100 before sending DATA")
                client.http.send_data(sid, payload, end_stream=True)
                client.transmit()
                headers, body = await client.read(sid)
                media = dict(headers).get(b"content-type", b"").split(b";", 1)[0]
                if path == "/echo":
                    if media != b"application/octet-stream" or body != payload:
                        raise ValueError("unexpected final buffered echo receipt")
                elif media != b"application/json" or json.loads(body) != {
                    "titles": ["Café", "Oak"], "count": 2,
                }:
                    raise ValueError("unexpected final streamed comparison receipt")
            return
        if streamed_comparison_only or streamed_comparison_one:
            prefix, suffix = b"item=Caf%C", b"3%A9+%26+Tea&item=Field+Notes"
            expected = b'{"titles":["Caf\xc3\xa9 & Tea","Field Notes"],"count":2}'
            lengths = (None,) if streamed_comparison_one else (len(prefix) + len(suffix), None)
            for length in lengths:
                sid = client.start_upload_proof(b"/catalog/streamed-comparison", prefix, length)
                client.http.send_data(sid, suffix, end_stream=True)
                client.transmit()
                headers, receipt = await client.read(sid)
                media = dict(headers).get(b"content-type")
                if media != b"application/json" or receipt != expected:
                    raise ValueError("streamed HTTP/3 form did not return the exact typed comparison")
            if streamed_comparison_one:
                print("h3 streamed comparison POST: exact UTF-8 receipt without Content-Length")
            return
        if upload_barrier is not None:
            encoded = b"title=Caf%C3%A9"
            for declared in (len(encoded), None):
                sid = client.start_upload_proof(b"/catalog/upload-proof", b"title=", declared)
                await upload_barrier()
                client.http.send_data(sid, encoded[len(b"title="):], end_stream=declared is None)
                if declared is not None:
                    client.http.send_headers(sid, [(b"x-import-source", b"catalog")], end_stream=True)
                client.transmit()
                headers, receipt = await client.read(sid)
                media = dict(headers).get(b"content-type", b"").split(b";", 1)[0]
                if media != b"application/json" or json.loads(receipt) != {"title": "Café"}:
                    raise ValueError("streamed upload did not return the exact receipt")
                if upload_receipt_observer is not None:
                    await upload_receipt_observer()
            if multipart_barrier is not None:
                title, filename, payload = "Café supplement", "notes.bin", b"\x00\xffdoc\x7f"
                content_type, data = make_attachment_form(title, filename, payload)
                boundary = b"\r\n--shanhai-catalog-attachment\r\n"
                split = data.index(boundary) + len(boundary)
                sid = client.start_upload_proof(
                    b"/catalog/streamed-attachment-preview", data[:split], None, content_type
                )
                await multipart_barrier("title")
                client.http.send_data(sid, data[split:], end_stream=True)
                client.transmit()
                headers, receipt = await client.read(sid)
                media = dict(headers).get(b"content-type", b"").split(b";", 1)[0]
                expected = {"title": title, "filename": filename,
                            "content_type": "application/octet-stream", "bytes": list(payload)}
                if media != b"application/json" or json.loads(receipt) != expected:
                    raise ValueError("streamed multipart did not preserve the exact metadata and bytes")
                await multipart_barrier("receipt")
            decision = b"decision=skip&"
            sid = client.start_upload_proof(
                b"/catalog/import-decision", decision, len(decision + encoded)
            )
            headers, receipt = await client.read(sid)
            if (dict(headers).get(b"content-length") != b"15"
                    or receipt != b"import skipped\n"
                    or sid not in client.stopped_before_fin):
                raise ValueError("expected automatic request-side stop before a complete skip receipt")
            verify("/", *await client.read(client.request("/")))
            return
        if paced_only:
            return await paced_get(client)
        if attachment_only:
            title, filename, payload = "Café supplement", "notes.bin", b"\x00\xffdoc\x7f"
            content_type, data = make_attachment_form(title, filename, payload)
            sid = client.request(
                "/catalog/attachment-preview", method=b"POST", data=data,
                fields=[(b"content-type", content_type)],
            )
            headers, body = await client.read(sid)
            media = dict(headers).get(b"content-type", b"").split(b";", 1)[0]
            expected = {"title": title, "filename": filename,
                        "content_type": "application/octet-stream", "bytes": list(payload)}
            if media != b"application/json" or json.loads(body) != expected:
                raise ValueError("HTTP/3 attachment preview did not preserve metadata and bytes")
            print("h3 attachment preview: exact title, filename, media type and binary bytes")
            return
        if form_only:
            titles = ["Café + Maps", "Tea & Paper"]
            data = urlencode([("item", title) for title in titles]).encode("ascii")
            sid = client.request(
                "/catalog/compare", method=b"POST", data=data,
                fields=[(b"content-type", b"application/x-www-form-urlencoded")],
            )
            headers, body = await client.read(sid)
            media = dict(headers).get(b"content-type", b"").split(b";", 1)[0]
            if media != b"application/json" or json.loads(body) != {"titles": titles}:
                raise ValueError("HTTP/3 catalog comparison did not preserve both form values")
            print("h3 catalog form: exact ordered titles decoded from a repeated field")
            return
        if assets_only:
            await check_asset(client)
            return
        if preferences_only:
            await check_preferences(client)
            return
        if grouped_response_only:
            await check_grouped_response(client)
            return
        if sse_only:
            await check_sse_replay(client)
            await check_grouped_response(client)
            return
        verify("/", *await client.read(client.request("/")))
        if root_only:
            return
        await check_preferences(client)
        # Percent-escape hex case does not change the decoded UTF-8 ID.
        for path in USER_ID_PATHS:
            verify(path, *await client.read(client.request(path)), expected_id="Café Nord")
        if get_only:
            verify("/users/7", *await client.read(client.request("/users/7")))
            return
        await check_asset(client)
        # The SSE producer pauses between events. A second stream must be able
        # to finish on this connection before the final event arrives.
        sid = client.request("/events")
        first_event = asyncio.Event()
        events = asyncio.create_task(client.read(sid, first_event=first_event))
        first = asyncio.create_task(first_event.wait())
        try:
            await asyncio.wait((first, events), return_when=asyncio.FIRST_COMPLETED)
            if events.done():
                await events  # Report a stream error before the generic assertion.
                raise ValueError("the first event did not arrive before stream end")
            second = client.request("/users/7")
            verify("/users/7", *await client.read(second))
            headers, body = await events
        finally:
            for task in (first, events):
                if not task.done():
                    task.cancel()
            await asyncio.gather(first, events, return_exceptions=True)
        if client.finished.index(second) >= client.finished.index(sid):
            raise ValueError("a streaming response blocked a second request")
        if dict(headers).get(b"content-type") != b"text/event-stream" or body != (
            b"id: 1\ndata: start\n\nid: 2\ndata: done\n\n"
        ):
            raise ValueError("unexpected SSE headers or event bytes")
        print("h3 SSE + parallel GET: ok")
        # Method discovery and an ordinary unsupported method on a POST-only
        # resource must advertise the same methods on the authenticated session.
        for method, status, expected_body in (
            (b"OPTIONS", b"204", b""),
            (b"GET", b"405", b"method not allowed"),
        ):
            head, body = await client.read(client.request("/echo", method=method), status=status)
            allow = [value for name, value in head if name == b"allow"]
            if allow != [b"POST, OPTIONS"] or body != expected_body:
                raise ValueError(f"{method!r} /echo: unexpected Allow or response body")
        print("h3 POST-only route OPTIONS/GET method discovery: ok")
        data = bytes(range(256)) * 512
        for trailers in ((), ((b"x-client-note", b"complete"),)):
            sid = client.request("/echo", method=b"POST", data=data, trailers=trailers)
            head, body = await client.read(sid)
            if body != data or dict(head).get(b"content-length") != str(len(data)).encode():
                raise ValueError(f"echo did not preserve {len(data)} bytes and Content-Length")
            print(f"h3 echo {len(data)} bytes, trailers={bool(trailers)}: ok")
        # The declared 256 KiB upload cap is route-specific.
        sid = client.request("/echo", method=b"POST", data=data + data + b".")
        await client.read(sid, status=b"413")
        print("h3 upload limit: ok")
    # A new QUIC connection must still fit with max_connections=1 once the
    # prior one has drained. Last-Event-ID selects the remaining event.
    async with connect(HOST, port, configuration=cfg, create_protocol=Client) as client:
        await check_sse_replay(client)


def check_asset_head_curl(port, ca_file):
    # -q disables user config; no proxies or HTTP/2 fallback on this loopback.
    result = subprocess.run(
        ["curl", "-q", "--silent", "--show-error", "--http3-only",
         "--noproxy", "*", "--resolve", f"{SERVER_NAME}:{port}:{HOST}",
         "--cacert", str(ca_file), "--max-time", str(TIMEOUT),
         "--head", "--dump-header", "-", "--output", os.devnull,
         "--write-out", "\n%{http_version} %{response_code} %{size_download}\n",
         f"https://{SERVER_NAME}:{port}/assets/guide.txt"],
        capture_output=True, timeout=TIMEOUT + 1, check=False,
    )
    if result.returncode:
        raise ValueError(f"curl HEAD failed: {result.stderr.decode(errors='replace').strip()}")
    lines = result.stdout.splitlines()
    if not lines or lines[0].split()[:2] != [b"HTTP/3", b"200"] or lines[-1] != b"3 200 0":
        raise ValueError(f"curl did not report a bodyless HTTP/3 HEAD: {lines!r}")

    def values(name):
        return [line.split(b":", 1)[1].strip() for line in lines
                if line.lower().startswith(name + b":")]

    length = str(len(b"Shanhai HTTP/3 asset\n")).encode()
    etag = values(b"etag")
    if (values(b"content-length") != [length] or values(b"content-type") != [b"text/plain"]
            or len(etag) != 1 or not etag[0].startswith(b'"') or not etag[0].endswith(b'"')):
        raise ValueError(f"curl HEAD did not describe the asset representation: {lines!r}")
    print("h3 curl asset HEAD: verified a 200 with representation metadata and no body")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    focus = parser.add_mutually_exclusive_group()
    focus.add_argument("--verified-get-only", action="store_true",
                        help="verify authenticated ordinary GETs and their server outcomes only")
    focus.add_argument("--verified-sse-only", action="store_true",
                       help="verify authenticated SSE replay and caught-up termination only")
    focus.add_argument("--verified-assets-only", action="store_true",
                       help="verify an authenticated embedded asset, its range and cache validator")
    focus.add_argument("--verified-attachment-only", action="store_true",
                       help="verify a multipart catalog attachment over authenticated QUIC")
    focus.add_argument("--verified-paced-get-only", action="store_true",
                       help="measure 12 serial authenticated GETs on one HTTP/3 connection")
    focus.add_argument("--verified-form-only", action="store_true",
                       help="verify a URL-encoded catalog comparison over authenticated QUIC")
    focus.add_argument("--verified-curl-head-only", action="store_true",
                       help="verify authenticated asset HEAD using HTTP/3-enabled curl")
    args = parser.parse_args()
    if not os.environ.get("SHANHAI_QUICHE_LIB"):
        if os.environ.get("SHANHAI_H3_ALLOW_SKIP") == "1":
            print("SKIP: SHANHAI_QUICHE_LIB not set", file=sys.stderr)
            return 77
        print(
            "ERROR: SHANHAI_QUICHE_LIB is not set. Set it to the libquiche "
            "path, or set SHANHAI_H3_ALLOW_SKIP=1 to skip explicitly.",
            file=sys.stderr,
        )
        return 1
    binary = Path("_build/h3_example/native/release/build/examples/h3/h3.exe").resolve()
    with tempfile.TemporaryDirectory(prefix="shanhai-h3-ca-") as directory:
        work = Path(directory)
        make_fixtures(work)
        certdir = work / "server/tls/test_fixtures"
        certdir.mkdir(parents=True)
        (work / "server.pem").replace(certdir / "cert.pem")
        (work / "server.key").replace(certdir / "key.pem")
        return run_smoke(binary, work, get_only=args.verified_get_only,
                         sse_only=args.verified_sse_only, assets_only=args.verified_assets_only,
                         curl_head_only=args.verified_curl_head_only,
                         form_only=args.verified_form_only,
                         attachment_only=args.verified_attachment_only,
                         paced_only=args.verified_paced_get_only)


def run_smoke(binary, work, *, get_only, sse_only, assets_only, curl_head_only,
              form_only, attachment_only, paced_only):
    port = free_udp_port()
    env = dict(os.environ, SHANHAI_HOST=HOST, SHANHAI_PORT=str(port), SHANHAI_MAX_CONNECTIONS="1")
    library = Path(env["SHANHAI_QUICHE_LIB"])
    if library.is_file() or "/" in env["SHANHAI_QUICHE_LIB"]:
        env["SHANHAI_QUICHE_LIB"] = str(library.resolve())
    server = subprocess.Popen(
        [binary], cwd=work, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True
    )
    code = 0
    stderr = ""
    paced_report = None
    try:
        # Include the QUIC handshake, all requests and connection teardown
        # in one deadline. A separate UDP readiness probe can itself hang.
        if curl_head_only:
            check_asset_head_curl(port, work / "ca.pem")
        else:
            paced_report = asyncio.run(asyncio.wait_for(
                check_http3(port, work / "ca.pem", get_only=get_only, sse_only=sse_only,
                            assets_only=assets_only, form_only=form_only,
                            attachment_only=attachment_only, paced_only=paced_only),
                timeout=TIMEOUT,
            ))
    except (asyncio.TimeoutError, subprocess.TimeoutExpired):
        print(f"FAIL: HTTP/3 did not finish within {TIMEOUT}s", file=sys.stderr)
        code = 1
    except (OSError, ValueError) as exc:
        print(f"FAIL: HTTP/3: {exc}", file=sys.stderr)
        code = 1
    finally:
        server.kill()
        try:
            _, stderr = server.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill()
            _, stderr = server.communicate(timeout=5)
    if code != 0:
        if stderr:
            print(stderr, file=sys.stderr, end="")
        return code
    if paced_only:
        records = [line for line in stderr.splitlines() if line.startswith("h3 outcome ")]
        if paced_report is None or records != ["h3 outcome completed GET / 200"] * (PACED_SAMPLES + 1):
            print("FAIL: paced GET did not produce one completion per request", file=sys.stderr)
            return 1
        with binary.open("rb") as executable:
            digest = hashlib.sha256()
            for block in iter(lambda: executable.read(1024 * 1024), b""):
                digest.update(block)
        paced_report.update(executable_sha256=digest.hexdigest(), aioquic=version("aioquic"),
                            python=platform.python_version(), machine=platform.machine(),
                            kernel_release=platform.release())
        print(json.dumps(paced_report, sort_keys=True))
        return 0
    if form_only or attachment_only:
        path, kind = (("/catalog/attachment-preview", "attachment") if attachment_only
                      else ("/catalog/compare", "form"))
        records = [line for line in stderr.splitlines() if line.startswith("h3 outcome ")]
        if records != [f"h3 outcome completed POST {path} 200"]:
            print(f"FAIL: expected one completed catalog {kind} POST", file=sys.stderr)
            return 1
        print(f"h3 authenticated catalog {kind} outcome: ok")
        return 0
    if curl_head_only:
        required = ["h3 outcome completed HEAD /assets/guide.txt 200"]
    else:
        required = []
    if sse_only:
        required.append("h3 outcome completed GET /grouped-response 200")
    check_assets = not curl_head_only and not get_only and not sse_only
    full_asset = "h3 outcome completed GET /assets/guide.txt 200"
    if check_assets:
        required.extend((
            full_asset,
            "h3 outcome completed GET /assets/guide.txt 206",
            "h3 outcome completed GET /assets/guide.txt 304",
        ))
    if not curl_head_only and not assets_only:
        required.append("h3 outcome completed GET / 200")
        if not sse_only:
            required.extend((
                "h3 outcome completed GET /users/7 200",
                "h3 outcome completed GET /preferences/defaults 200",
                "h3 outcome completed GET /preferences 200",
            ))
        if not get_only:
            required.extend((
                "h3 outcome completed GET /events 200",
                "h3 outcome completed GET /events 204",
            ))
        if not get_only and not sse_only:
            required.extend((
                "h3 outcome completed OPTIONS /echo 204",
                "h3 outcome completed GET /echo 405",
                "h3 outcome completed POST /echo 200",
                "h3 outcome body_too_large POST /echo 413",
            ))
    observed = stderr.splitlines()
    if not curl_head_only and not assets_only and not sse_only:
        canonical_user = f"h3 outcome completed GET {USER_ID_PATHS[0]} 200"
        if observed.count(canonical_user) != len(USER_ID_PATHS):
            print("FAIL: expected both URL spellings to log the same canonical user path",
                  file=sys.stderr)
            return 1
    missing = [line for line in required if line not in observed]
    if check_assets and observed.count(full_asset) != 2:
        print("FAIL: expected two completed full asset GETs", file=sys.stderr)
        return 1
    if check_assets and observed.count("h3 outcome completed GET /assets/guide.txt 206") != 2:
        print("FAIL: expected two completed partial asset GETs", file=sys.stderr)
        return 1
    if not any((curl_head_only, get_only, sse_only, assets_only)):
        for line in ("h3 outcome completed OPTIONS /echo 204", "h3 outcome completed GET /echo 405"):
            if observed.count(line) != 1:
                print(f"FAIL: expected exactly one {line}", file=sys.stderr)
                return 1
    if missing:
        print(f"FAIL: missing HTTP/3 observer outcomes: {missing!r}", file=sys.stderr)
        if stderr:
            print(stderr, file=sys.stderr, end="")
        return 1
    print("h3 server certificate and localhost name verified")
    print("h3 observer outcomes: ok")
    print("http3 smoke: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
