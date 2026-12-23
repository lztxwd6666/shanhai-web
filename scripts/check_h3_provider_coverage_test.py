"""Offline contract tests for the separate H3 report runner."""
import unittest

from check_h3_provider_coverage import RESULT, summarize, verify_log


class EvidenceTest(unittest.TestCase):
    def test_requires_unique_real_receipt_and_one_native_pass(self):
        marker = 'independent receipt'
        verify_log(f'{marker}\n{RESULT}\n', marker)
        for log in (RESULT, marker, f'{marker}\nTotal tests: 2, passed: 2, failed: 0.',
                    f'{marker}\n{marker}\n{RESULT}'):
            with self.assertRaises(ValueError):
                verify_log(log, marker)

    def test_reconciles_whole_report_without_applying_broad_gate(self):
        result = summarize('quic/lib.mbt: 9/20\nquic/udp.mbt: 4/10\nserver/h3.mbt: 2/10\nTotal: 15/40\n')
        self.assertEqual(result['total'], [15, 40])
        self.assertEqual(result['source_points']['quic/lib.mbt'], [9, 20])
        self.assertEqual(len(result['report_sha256']), 64)

    def test_empty_missing_or_invalid_report_fails(self):
        for report in ('', 'quic/lib.mbt: 9/20\nTotal: 9/20\n',
                       'quic/lib.mbt: 9/20\nquic/udp.mbt: 0/10\nTotal: 9/30\n',
                       'quic/lib.mbt: 9/20\nquic/udp.mbt: 4/10\nTotal: 15/30\n',
                       'quic/lib.mbt: 9/20\nquic/lib.mbt: 9/20\nTotal: 18/40\n'):
            with self.assertRaises(ValueError):
                summarize(report)


if __name__ == '__main__':
    unittest.main()
