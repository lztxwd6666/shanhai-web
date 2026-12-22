"""Deterministic checks for the paced measurement's reused socket contract."""

import unittest
from unittest.mock import patch

import hello_latency_smoke as probe


class Response:
    status = 200
    version = 11
    will_close = False

    def read(self, _limit):
        return probe.BODY


class Clock:
    def __init__(self):
        self.now = 0

    def monotonic_ns(self):
        return self.now

    def sleep(self, seconds):
        self.now += round(seconds * 1_000_000_000)


class Connection:
    def __init__(self, clock, replace=False):
        self.clock = clock
        self.replace = replace
        self.sock = None
        self.requests = 0
        self.closed = False

    def request(self, _method, _path):
        self.requests += 1
        if self.sock is None or (self.replace and self.requests == 2):
            self.sock = object()
        self.clock.now += 1_000_000

    def getresponse(self):
        return Response()

    def close(self):
        self.closed = True
        self.sock = None


class PacedMeasurementTests(unittest.TestCase):
    def measure(self, connection, clock):
        with (patch.object(probe.http.client, "HTTPConnection", return_value=connection),
              patch.object(probe.time, "monotonic_ns", clock.monotonic_ns),
              patch.object(probe.time, "sleep", clock.sleep),
              patch.object(probe, "WARMUP", 1),
              patch.object(probe, "SAMPLES", 2)):
            return probe.measure(1234)

    def test_replaced_plaintext_socket_is_not_a_reused_connection(self):
        clock = Clock()
        connection = Connection(clock, replace=True)
        with self.assertRaisesRegex(RuntimeError, "reused HTTP connection"):
            self.measure(connection, clock)
        self.assertTrue(connection.closed)

    def test_underpaced_measurement_fails_instead_of_reporting_target(self):
        clock = Clock()
        clock.sleep = lambda _seconds: None
        connection = Connection(clock)
        with self.assertRaisesRegex(RuntimeError, "configured spacing"):
            self.measure(connection, clock)
        self.assertTrue(connection.closed)

    def test_report_matches_observed_pacing_and_connection(self):
        clock = Clock()
        connection = Connection(clock)
        report = self.measure(connection, clock)
        self.assertEqual(connection.requests, 3)
        self.assertTrue(connection.closed)
        self.assertEqual(report["sessions"], 1)
        self.assertEqual(report["samples"], 2)
        self.assertEqual(report["start_spacing_ms"], 50)
        self.assertEqual(report["min_observed_start_spacing_ms"], 50)


if __name__ == "__main__":
    unittest.main()
