"""Feed a real (fixture-only) client export through the offline reader."""
import pathlib
import subprocess
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def replay(text):
    return subprocess.run([sys.executable, str(ROOT / "tools/replay_trace.py")],
                          text=True, input=text, capture_output=True, check=False)


class Replay(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        run = subprocess.run(["lua5.1", "tests/test_kwikcraft.lua", "--trace-fixture"], cwd=ROOT,
                             capture_output=True, text=True, check=True)
        cls.text = run.stdout.split(" passed,", 1)[0].rsplit("\n", 1)[0]

    def test_round_trip(self):
        run = replay(self.text)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("sold=5 cost=5151 proceeds=47500 lost=0 net=42349", run.stdout)
        self.assertIn("NO_POST", run.stdout)
        self.assertIn("FAILED", run.stdout)
        self.assertIn("open=0", run.stdout)
        self.assertIn("CRAFT", run.stdout)

    def test_cancel_relist(self):
        run = subprocess.run(["lua5.1", "tests/test_kwikcraft.lua", "--cancel-fixture"], cwd=ROOT,
                             capture_output=True, text=True, check=True)
        result = replay(run.stdout.split(" passed,", 1)[0].rsplit("\n", 1)[0])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PICKUP", result.stdout)
        self.assertIn("sold=2 cost=1061 proceeds=19950 lost=15 net=18874", result.stdout)
        self.assertIn("open=0", result.stdout)

    def test_evidence_tampering(self):
        for altered in [self.text.replace("19000 2060", "19000 2061"),
                        self.text.replace("- 10 18", "- 11 18"),
                        self.text.replace("- 3091 - -", "- 3092 - -"),
                        self.text.replace("2 0 QUOTE", "1 0 QUOTE")]:
            self.assertNotEqual(self.text, altered)
            self.assertEqual(replay(altered).returncode, 2)
    def test_bad_input(self):
        for text in ["", "os.execute('false')", "KC1 193 0", self.text[:-6],
                     self.text.replace(" SOLD ", " ALTERED "), self.text + "\nextra",
                     self.text.replace(" POST ", " BUY "), "x" * 75000]:
            result = replay(text)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("Traceback", result.stderr)
            self.assertNotIn("os.execute", result.stderr)

    def test_empty_window(self):
        self.assertEqual(replay("KC1 0 0").returncode, 0)


if __name__ == "__main__":
    unittest.main()
