"""Contract checks for the small SQLite receipt-latency probe."""
from contextlib import nullcontext
import unittest

from sqlite_receipt_latency import ROUTES, exchange, pair_order, summarize


class Reply:
    status, version, will_close = 200, 11, False

    def __init__(self, cache="no-store"):
        self.cache = cache

    def getheader(self, name):
        if name == "Content-Length":
            return str(len(ROUTES["receipt"][1]))
        return self.cache

    def read(self, length):
        return ROUTES["receipt"][1][:length]


class Connection:
    def __init__(self, response, replace=False):
        self.sock, self.response, self.replace = object(), response, replace

    def request(self, _method, _path):
        if self.replace:
            self.sock = object()

    def getresponse(self):
        return nullcontext(self.response)


class ReceiptProbeTests(unittest.TestCase):
    def test_order_is_balanced(self):
        orders = [pair_order(i) for i in range(8)]
        self.assertEqual(orders, [("availability", "receipt"), ("receipt", "availability")] * 4)

    def test_difference_summary_is_paired_not_difference_of_medians(self):
        ns = 1_000_000
        pairs = [{"availability_ns": a * ns, "receipt_ns": b * ns}
                 for a, b in [(1, 9), (2, 10), (7, 11), (8, 3)]]
        self.assertEqual(summarize(pairs)["receipt_minus_availability"],
                         {"median": 6.0, "min": -5.0, "max": 8.0})

    def test_accepts_complete_receipt(self):
        connection = Connection(Reply())
        start, elapsed = exchange(connection, connection.sock, "GET", *ROUTES["receipt"])
        self.assertGreater(start, 0)
        self.assertGreaterEqual(elapsed, 0)

    def test_receipt_must_be_uncached_on_the_original_socket(self):
        for response, replaces in [(Reply(cache=None), False), (Reply(), True)]:
            connection = Connection(response, replaces)
            with self.subTest(replaces=replaces), self.assertRaises(RuntimeError):
                exchange(connection, connection.sock, "GET", *ROUTES["receipt"])


if __name__ == "__main__":
    unittest.main()
