"""uv run test_engine.py    (the first run downloads Pocket TTS and Qwen, about 2 GB)"""

import unittest

import numpy as np

import engine
import rewrite

VOICE = "peter_yearsley"
SAMPLES = {
    "  Leading “curly” it’s five… 🎉 done.": ["Leading", "curly", "it’s", "five", "done"],
    "Costs much more\nnext line •\tTab": ["Costs", "much", "more", "next", "line", "Tab"],
    "Set the supply to 7.4 V on 3 March, at AT&T.": [
        "Set", "the", "supply", "to", "7.4 V", "on", "3", "March", "at", "AT&T",
    ],
    "We waited—quietly, well-known to all.": [
        "We", "waited", "quietly", "well-known", "to", "all",
    ],
    "Write to support@example.com, please.": ["Write", "to", "support@example.com", "please"],
}  # fmt: skip


def in_text(text, words):
    units = text.encode("utf-16-le")
    return [units[2 * int(w[0]) : 2 * int(w[1])].decode("utf-16-le") for w in words]


def text_of(pieces):
    return " ".join(piece.spoken for piece in pieces)


class GuardTest(unittest.TestCase):
    def check(self, sentence, rewritten, expected):
        self.assertEqual(text_of(rewrite.guarded(sentence, rewritten)), expected)

    def test_a_number_and_its_unit_become_words(self):
        pieces = rewrite.guarded("Set it to 7.4 V first.", "Set it to seven point four volts first.")
        self.assertEqual(text_of(pieces), "Set it to seven point four volts first.")
        piece = next(p for p in pieces if p.rewritten)
        self.assertEqual("Set it to 7.4 V first."[piece.start : piece.end], "7.4 V")

    def test_a_changed_plain_word_is_put_back(self):
        self.check("Anna has 3 red apples.", "Hannah has three red pears.", "Anna has three red apples.")

    def test_a_change_to_a_number_and_the_plain_word_after_it_is_put_back(self):
        self.check("It has 64 GPUs.", "It has sixty four gigaprocessors.", "It has 64 GPUs.")

    def test_two_dates_keep_their_own_numbers(self):
        self.check(
            "From 3 March to 5 March.",
            "From the third of March to the fifth of March.",
            "From the third of March to the fifth of March.",
        )

    def test_dropped_words_are_put_back(self):
        self.check("It was 5 mm, not more.", "It was five millimeters.", "It was 5 mm, not more.")
        self.check("He met Dr. Lund.", "He met.", "He met Dr. Lund.")

    def test_added_words_are_removed(self):
        self.check("Plain words here.", "Sure! Plain words here.", "Plain words here.")


class PathTest(unittest.TestCase):
    def test_moves_forward_only(self):
        scores = np.log(np.array([[0.9, 0.1, 0.1], [0.1, 0.9, 0.1], [0.8, 0.5, 0.1], [0, 0.1, 0.9]]) + 1e-9)
        self.assertEqual(list(engine.forward_path(scores)), [0, 1, 1, 2])

    def test_one_token(self):
        self.assertEqual(list(engine.forward_path(np.zeros((3, 1)))), [0, 0, 0])


class SpeakerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.speaker = engine.Speaker()

    def test_each_word_maps_back_to_its_own_text(self):
        for text, expected in SAMPLES.items():
            _, words = self.speaker.speak(text, VOICE, True)
            self.assertEqual(in_text(text, words), expected)

    def test_markdown_link_keeps_the_words_after_it(self):
        text = "See [the docs](https://x.com) at home."
        _, words = self.speaker.speak(text, VOICE, True)
        self.assertEqual(in_text(text, words)[-1], "home")

    def test_times_rise_and_stay_inside_the_audio(self):
        # Long enough to need several chunks.
        text = "The river rose quickly, and nobody in the village had expected it, " * 12
        audio, words = self.speaker.speak(text, VOICE, True)
        times = [t for word in words for t in word[2:]]
        self.assertEqual(times, sorted(times))
        self.assertLessEqual(times[-1], len(audio) / engine.SAMPLE_RATE + 1e-6)
        self.assertEqual(len(words), 12 * 12)

    def test_spelling_out_is_an_option(self):
        speaker, text = self.speaker, "Set it to 7.4 V first."
        rewriter, speaker.rewriter = speaker.rewriter, None  # fails if it is asked
        try:
            _, words = speaker.speak(text, VOICE, False)
        finally:
            speaker.rewriter = rewriter
        self.assertEqual(in_text(text, words), ["Set", "it", "to", "7.4", "V", "first"])

    def test_plain_text_is_not_sent_to_the_model(self):
        rewriter = self.speaker.rewriter
        generate, rewriter._generate = rewriter._generate, lambda _: self.fail("asked the model")
        try:
            self.assertEqual(text_of(rewriter.rewrite("Plain words, all of them.")), "Plain words, all of them.")
        finally:
            rewriter._generate = generate

    def test_one_huge_token_does_not_fail(self):
        audio, _ = self.speaker.speak("x" * 300, VOICE, True)
        self.assertGreater(len(audio), 0)

    def test_nothing_to_say(self):
        for text in ("", " ", "🎉", "…"):
            self.assertEqual(self.speaker.speak(text, VOICE, True)[1], [])


if __name__ == "__main__":
    unittest.main()
