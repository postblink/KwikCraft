"""Release tool checks. No network: the one function that sends requests is replaced."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import release  # noqa: E402

VERSIONS = [{"id": 7, "gameVersionTypeID": release.CF_FOREVER_TYPE, "name": release.PATCH},
            {"id": 8, "gameVersionTypeID": 1, "name": release.PATCH}]


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.out = Path(folder.name) / "out"
        self.calls = []

    def run_store(self, name, upload, answers, **env):
        answers = iter(answers)

        def send(url, headers, body=None):
            self.calls.append((url, headers, body))
            return next(answers)

        with mock.patch.object(release, "send", send), mock.patch.dict(os.environ, env, clear=True), \
                mock.patch("builtins.print"):
            release.store(name, self.out, upload)

    def stage(self):
        self.out.mkdir()
        (self.out / "version").write_text("9.9.9")
        (self.out / "notes.md").write_text("- Notes")
        (self.out / "KwikCraft-9.9.9.zip").write_bytes(b"zip bytes")
        digest = release.hashlib.sha256(b"zip bytes").hexdigest()
        (self.out / "SHA256SUMS").write_text(f"{digest}  KwikCraft-9.9.9.zip\n")

    def test_tag_must_match_the_addon(self):
        with self.assertRaisesRegex(ValueError, "does not match"):
            release.prepare(self.out, "v0.0.1")
        self.assertFalse(self.out.exists())

    def test_current_version_has_notes(self):
        notes = release.changelog("1.2.5")
        self.assertIn("80 Shadow Oil", notes)
        self.assertNotIn("## ", notes)
        with self.assertRaisesRegex(ValueError, "no section"):
            release.changelog("1.2")

    def test_curseforge_upload(self):
        self.stage()
        self.run_store("curseforge", True, [json.dumps(VERSIONS), b'{"id": 42}'], CF_API_KEY="k")
        url, headers, body = self.calls[1]
        self.assertTrue(url.endswith("/projects/1895660/upload-file"))
        self.assertEqual(headers["X-Api-Token"], "k")
        for part in (b'"gameVersions": [7]', b'"releaseType": "beta"', b"zip bytes", b'filename="KwikCraft-9.9.9.zip"'):
            self.assertIn(part, body)

    def test_check_never_uploads(self):
        self.stage()
        self.run_store("curseforge", False, [json.dumps(VERSIONS)], CF_API_KEY="k")
        self.assertEqual([call[2] for call in self.calls], [None])

    def test_unknown_game_version_stops_before_upload(self):
        self.stage()
        with self.assertRaisesRegex(ValueError, "exactly one"):
            self.run_store("curseforge", True, [json.dumps(VERSIONS[1:])], CF_API_KEY="k")
        self.assertEqual(len(self.calls), 1)

    def test_missing_token_sends_nothing(self):
        self.stage()
        with self.assertRaisesRegex(ValueError, "CF_API_KEY"):
            self.run_store("curseforge", True, [])
        self.assertEqual(self.calls, [])

    def test_changed_zip_is_refused(self):
        self.stage()
        (self.out / "KwikCraft-9.9.9.zip").write_bytes(b"other")
        with self.assertRaisesRegex(ValueError, "checksum"):
            self.run_store("curseforge", True, [], CF_API_KEY="k")
        self.assertEqual(self.calls, [])

    def test_unreadable_receipt_is_still_an_upload(self):
        self.stage()
        self.run_store("curseforge", True, [json.dumps(VERSIONS), b"<html>"], CF_API_KEY="k")
        self.assertEqual(len(self.calls), 2)

    def test_wago_token_goes_only_to_the_upload(self):
        self.stage()
        game = json.dumps({"patches": {"forever": [release.PATCH]}})
        self.run_store("wago", True, [game, b"{}"], WAGO_API_TOKEN="w", WAGO_PROJECT_ID="Abc123")
        self.assertEqual(self.calls[0][1], {})
        self.assertTrue(self.calls[1][0].endswith("/projects/Abc123/version"))
        self.assertIn(b'"supported_forever_patches": ["1.60.1"]', self.calls[1][2])


if __name__ == "__main__":
    unittest.main()
