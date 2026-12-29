"""Only use synthetic files in temporary folders."""

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import dictionaries as d


class UpdateTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def snapshot(self, data):
        index = hashlib.sha256(data).hexdigest()
        (self.root / (index + ".sqlite")).write_bytes(data)
        return {"index": index, "blob": index[:40]}

    def test_activate_rollback_and_bundled(self):
        a = self.snapshot(b"first")
        b = self.snapshot(b"next")
        d.activate(self.root, d.state(self.root), a)
        d.activate(self.root, d.state(self.root), b)
        d.run(self.root, "rollback")
        self.assertEqual(d.state(self.root)["current"], a)
        d.run(self.root, "bundled")
        self.assertIsNone(d.state(self.root)["current"])
        d.run(self.root, "rollback")
        self.assertEqual(d.state(self.root)["current"], a)

    def test_reject_mismatched_and_truncated_downloads(self):
        d.activate(self.root, d.state(self.root), self.snapshot(b"existing"))
        old = d.state(self.root)
        data = "かな /仮名/\n".encode("euc_jp")
        for blob in [
            "0" * 40,
            hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest(),
        ]:
            with self.assertRaises(ValueError):
                d.install(self.root, old, blob, data)
            self.assertEqual(d.state(self.root), old)

    def test_no_download_for_unchanged_blob(self):
        a = self.snapshot(b"first")
        d.activate(self.root, d.state(self.root), a)
        with patch.object(
            d, "fetch", return_value=json.dumps({"sha": a["blob"]})
        ) as fetch:
            d.run(self.root, "update")
            fetch.assert_called_once_with(d.API, 65536)

    def test_reject_invalid_previous(self):
        a = self.snapshot(b"first")
        d.activate(self.root, d.state(self.root), a)
        d.activate(self.root, d.state(self.root), self.snapshot(b"second"))
        old = d.state(self.root)
        (self.root / (a["index"] + ".sqlite")).write_bytes(b"broken")
        with self.assertRaises(ValueError):
            d.run(self.root, "rollback")
        self.assertEqual(d.state(self.root), old)

    def test_monthly_job_is_separate_from_ime(self):
        agent = self.root / "test.plist"
        with (
            patch.object(d, "AGENT", agent),
            patch.object(d.subprocess, "run") as launch,
        ):
            d.schedule(True)
            job = d.plistlib.loads(agent.read_bytes())
            self.assertEqual(job["StartCalendarInterval"]["Day"], 1)
            self.assertEqual(job["ProgramArguments"][-1], "update")
            d.schedule(False)
            self.assertFalse(agent.exists())
            self.assertEqual(launch.call_count, 2)


if __name__ == "__main__":
    unittest.main()
