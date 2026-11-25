"""uv run test_engine.py    (needs both models; the first run downloads about 5 GB)"""

import json
import os
import subprocess
import sys
import unittest
from pathlib import Path


@unittest.skipIf("CI" in os.environ, "needs the voice models")
class EngineTest(unittest.TestCase):
    def test_the_model_can_be_changed_and_changed_back(self):
        def speak(id, model, voice):
            return {"id": id, "cmd": "speak", "text": "A word.", "model": model, "voice": voice, "spell_out": True}

        requests = [
            {"id": 1, "cmd": "load", "model": "kokoro"},
            speak(2, "kokoro", "bm_george"),
            speak(3, "pocket", "peter_yearsley"),  # loads it
            speak(4, "kokoro", "bm_george"),
            {"id": 5, "cmd": "load", "model": "nothing"},
            {"id": 6, "cmd": "load", "model": "pocket"},
        ]
        run = subprocess.run(
            [sys.executable, Path(__file__).with_name("engine.py")],
            input="".join(json.dumps(r) + "\n" for r in requests),
            capture_output=True,
            text=True,
        )
        replies = {r["id"]: r for r in map(json.loads, run.stdout.splitlines())}
        self.assertIn("bm_george", replies[1]["voices"])
        for id in (2, 3, 4):
            self.assertEqual([w[:2] for w in replies[id]["words"]], [[0, 1], [2, 6]])
        self.assertIn("nothing", replies[5]["error"])
        self.assertIn("peter_yearsley", replies[6]["voices"])


if __name__ == "__main__":
    unittest.main()
