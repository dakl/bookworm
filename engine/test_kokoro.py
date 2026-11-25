"""uv run test_kokoro.py    (needs the Kokoro files in ~/.cache/kokoro)"""

import os
import unittest

import kokoro

SAMPLES = {
    "  Leading “curly” it’s 5pm… 🎉 done.": ["Leading", "curly", "it’s", "5pm", "done"],
    "Costs 3.5 % more\nnext line •\tTab": ["Costs", "3.5", "more", "next", "line", "Tab"],
    "AT&T paid $1,234.50 well-known": ["AT&T", "paid", "1,234.50", "well-known"],
}


@unittest.skipIf("CI" in os.environ, "needs the voice models")
class KokoroTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.speaker = kokoro.Speaker()

    def test_each_word_maps_back_to_its_own_text(self):
        for text, expected in SAMPLES.items():
            _, words = self.speaker.speak(text, "bm_george")
            units = text.encode("utf-16-le")
            got = [units[2 * w[0] : 2 * w[1]].decode("utf-16-le") for w in words]
            self.assertEqual(got, expected)

    def test_markdown_link_keeps_the_words_after_it(self):
        text = "See [the docs](https://x.com) at home."
        _, words = self.speaker.speak(text, "bm_george")
        self.assertEqual(text[words[-1][0] : words[-1][1]], "home")

    def test_times_rise_and_stay_inside_the_audio(self):
        # Long enough to need several chunks.
        text = "The river rose quickly, and nobody in the village had expected it, " * 12
        audio, words = self.speaker.speak(text, "af_heart")
        times = [t for word in words for t in word[2:]]
        self.assertEqual(times, sorted(times))
        self.assertLessEqual(times[-1], len(audio) / kokoro.SAMPLE_RATE)
        self.assertEqual(len(words), 12 * 12)

    def test_one_huge_token_does_not_fail(self):
        audio, _ = self.speaker.speak("x" * 3000, "bm_george")
        self.assertGreater(len(audio), 0)

    def test_nothing_to_say(self):
        for text in ("", " ", "🎉"):
            self.assertEqual(self.speaker.speak(text, "bm_george")[1], [])


if __name__ == "__main__":
    unittest.main()
