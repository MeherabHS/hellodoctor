"""Unit tests for error_alert.py (no database, docker or network needed).

Run: python -m unittest test_error_alert.py
"""
import json
import os
import tempfile
import unittest
from unittest import mock

import error_alert as a

ROW = ["f1", "ERROR", "REDIS", "Admission::RateLimitStore", "RATE_LIMIT_SERVICE_UNAVAILABLE", "3"]
SETTINGS = {"TELEGRAM_BOT_TOKEN": "synthetic", "TELEGRAM_CHAT_ID": "1"}


class AlertTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.state = os.path.join(folder.name, "sent.json")
        for patch in (
            mock.patch.object(a, "STATE_FILE", self.state),
            mock.patch.dict(os.environ, SETTINGS),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def run_once(self, rows, arrives=True, at=1_000_000.0):
        with mock.patch.object(a, "psql", return_value=rows), \
             mock.patch.object(a, "send", return_value=arrives) as send, \
             mock.patch.object(a.time, "time", return_value=at):
            return a.main(), [call.args[0] for call in send.call_args_list]

    def test_a_problem_is_reported_once_and_again_only_much_later(self):
        code, first = self.run_once([ROW])
        self.assertEqual((code, len(first)), (0, 1))
        self.assertIn("REDIS/Admission::RateLimitStore RATE_LIMIT_SERVICE_UNAVAILABLE (3×)", first[0])
        self.assertEqual(self.run_once([ROW], at=1_000_120.0), (0, []))
        _, later = self.run_once([ROW], at=1_000_000.0 + a.REMIND_HOURS * 3600)
        self.assertEqual(len(later), 1)

    def test_a_message_that_did_not_arrive_is_tried_again(self):
        self.assertEqual(self.run_once([ROW], arrives=False)[0], 1)
        self.assertFalse(os.path.exists(self.state))
        self.assertEqual(len(self.run_once([ROW], at=1_000_120.0)[1]), 1)

    def test_many_problems_make_one_short_message(self):
        rows = [[f"f{n}", *ROW[1:]] for n in range(20)]
        _, sent = self.run_once(rows)
        self.assertEqual(len(sent), 1)
        self.assertIn("and 12 more", sent[0])
        self.assertLess(len(sent[0]), 1200)

    def test_nothing_to_say_and_no_database(self):
        self.assertEqual(self.run_once([]), (0, []))
        self.assertEqual(self.run_once(None), (1, []))

    def test_the_error_text_is_never_read_and_odd_characters_are_cut(self):
        self.assertNotIn("error_message", a.QUERY)
        self.assertEqual(a.plain("jane@example.com <b>"), "janeexample.com b")

    def test_a_damaged_memory_file_does_not_stop_the_alert(self):
        with open(self.state, "w", encoding="utf-8") as fh:
            fh.write("[1, 2")
        self.assertEqual(len(self.run_once([ROW])[1]), 1)
        with open(self.state, encoding="utf-8") as fh:
            self.assertEqual(list(json.load(fh)), ["f1"])

    def test_without_telegram_settings_it_says_so(self):
        with mock.patch.dict(os.environ, {"TELEGRAM_BOT_TOKEN": ""}):
            self.assertEqual(self.run_once([ROW]), (1, []))


if __name__ == "__main__":
    unittest.main()
