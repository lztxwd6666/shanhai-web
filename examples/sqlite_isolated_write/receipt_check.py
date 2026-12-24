"""Exercise the keyed stock write and its separate, read-only HTTP receipt."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import http.client
import sqlite3
import time


def request(address, method, path):
    with closing(http.client.HTTPConnection(address, timeout=6)) as client:
        client.request(method, path)
        with client.getresponse() as response:
            return response.status, response.read(), response.getheader("Cache-Control")


def snapshot(database):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as conn:
        conn.execute("BEGIN")
        stock, = conn.execute("SELECT units FROM stock WHERE id = 1").fetchone()
        rows = conn.execute(
            "SELECT reservation_id, units FROM receipts ORDER BY reservation_id"
        ).fetchall()
        return stock, rows


def verify_receipts(executable, database, serving):
    missing = (404, b"no committed receipt", "no-store")
    saved = (200, b"reserved order-42 1", "no-store")
    order = "/reservations/order-42"
    with serving(executable, database) as (address, _):
        absent = request(address, "GET", order)
        assert absent == missing, f"unseen reservation receipt: {absent!r}"
        # Send exactly one command. Do not read its HTTP acknowledgement.
        with closing(http.client.HTTPConnection(address, timeout=6)) as lost:
            lost.request("POST", order + "/1")
            until = time.monotonic() + 5
            while snapshot(database) == (3, []):
                assert time.monotonic() < until, "stock command did not settle"
                time.sleep(0.01)
        assert snapshot(database) == (2, [("order-42", 1)])

    # Reconcile through a fresh app instance; no second write is needed.
    with serving(executable, database) as (one, _), serving(executable, database) as (two, _):
        assert request(one, "GET", order) == saved
        assert request(one, "POST", order + "/1") == saved
        assert request(one, "POST", order + "/2")[:2] == (409, b"reservation ID conflict")
        assert request(one, "GET", order) == saved
        assert snapshot(database) == (2, [("order-42", 1)])
        assert request(one, "POST", "/reservations/short/3")[:2] == (409, b"declined")
        assert request(two, "GET", "/reservations/short") == missing
        assert request(one, "POST", "/reservations/not.valid/1")[:2] == (400, b"invalid reservation ID")
        # Different processes have different admission slots. Database state,
        # not an HTTP-process dictionary, arbitrates the shared business ID.
        reserve = "/reservations/shared-13/1"
        with ThreadPoolExecutor(max_workers=2) as pool:
            submitted = [pool.submit(request, peer, "POST", reserve) for peer in (one, two)]
            assert [f.result(timeout=7) for f in submitted] == [
                (200, b"reserved shared-13 1", "no-store")
            ] * 2
        assert request(two, "GET", "/reservations/shared-13")[:2] == (200, b"reserved shared-13 1")
    assert snapshot(database) == (1, [("order-42", 1), ("shared-13", 1)])


def verify_read_during_write(executable, database, serving):
    """An admitted write does not prevent reading the last committed state."""
    known = "/reservations/confirmed"
    pending = "/reservations/in-flight"
    first = (200, b"reserved confirmed 1", "no-store")
    second = (200, b"reserved in-flight 1", "no-store")
    with serving(executable, database) as (address, _):
        assert request(address, "POST", known + "/1") == first
        # Keep an ordinary write transaction open just long enough to observe
        # both slots. Release it before waiting for the admitted POST to settle.
        with ThreadPoolExecutor(max_workers=1) as pool, closing(sqlite3.connect(database)) as owner:
            owner.execute("BEGIN IMMEDIATE")
            future = pool.submit(request, address, "POST", pending + "/1")
            try:
                until = time.monotonic() + 2
                while request(address, "GET", "/availability")[:2] == (200, b"available"):
                    assert time.monotonic() < until, "write was not admitted"
                    time.sleep(0.01)
                assert request(address, "GET", "/availability")[:2] == (200, b"busy")
                assert snapshot(database) == (2, [("confirmed", 1)])
                observed = request(address, "GET", known)
                assert observed == first, f"committed receipt while writer busy: {observed!r}"
                assert request(address, "GET", pending) == (404, b"no committed receipt", "no-store")
                assert request(address, "POST", "/reserve/1") == (503, b"busy", "no-store")
            finally:
                owner.commit()
            assert future.result(timeout=6) == second
        assert request(address, "GET", pending) == second
    assert snapshot(database) == (1, [("confirmed", 1), ("in-flight", 1)])
