"""uv run test_pocket.py    (the first run downloads Pocket TTS and Tontaube, about 5 GB)"""

import os
import unittest

import numpy as np

import pocket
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

    def test_a_name_may_be_split_if_it_is_still_said(self):
        self.check("We use StyleTTS 2 here.", "We use Style TTS two here.", "We use Style TTS two here.")

    def test_a_number_is_never_said_in_part(self):
        # "and" and "point" stand both in the sentence and in the number.
        for written, spoken in (
            ("As in [11, 42] and then so.", "As in references eleven and forty-two and then so."),
            (
                "To 80.5% (7.7% point gain) now.",
                "To eighty point five percent (seven point seven percent point gain) now.",
            ),
            ("Below 10−6 of observing it.", "Below ten to the power of minus six of observing it."),
        ):
            self.check(written, spoken, spoken)

    def test_citations_are_left_out(self):
        self.check("It works [3, 45], and well [7].", "It works, and well.", "It works, and well.")
        self.check("Words (Le and Mikolov, 2014) and more (Dai et al., 2015).", "Words and more.", "Words and more.")
        self.check(
            "Our protocol (number IRB-AAAR8655) is here.",
            "Our protocol is here.",
            "Our protocol (number IRB-AAAR8655) is here.",
        )

    def test_a_joined_word_is_split(self):
        self.check("So that Fmust be 2 here.", "So that F must be two here.", "So that F must be two here.")


class PathTest(unittest.TestCase):
    def test_moves_forward_only(self):
        scores = np.log(np.array([[0.9, 0.1, 0.1], [0.1, 0.9, 0.1], [0.8, 0.5, 0.1], [0, 0.1, 0.9]]) + 1e-9)
        self.assertEqual(list(pocket.forward_path(scores)), [0, 1, 1, 2])

    def test_one_token(self):
        self.assertEqual(list(pocket.forward_path(np.zeros((3, 1)))), [0, 0, 0])


@unittest.skipIf("CI" in os.environ, "needs the voice models")
class SpeakerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.speaker = pocket.Speaker()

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
        self.assertLessEqual(times[-1], len(audio) / pocket.SAMPLE_RATE + 1e-6)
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

    def test_the_model_spells_out(self):
        for written, spoken in (
            ("Set it to 7.4 V first.", "Set it to seven point four volts first."),
            ("It has 27,040,500 weights.", "It has twenty-seven million forty thousand five hundred weights."),
            ("It is 3.57% on the test set [41].", "It is three point five seven percent on the test set."),
        ):
            self.assertEqual(text_of(self.speaker.rewriter.rewrite(written)), spoken)

    def test_one_huge_token_does_not_fail(self):
        audio, _ = self.speaker.speak("x" * 300, VOICE, True)
        self.assertGreater(len(audio), 0)

    def test_nothing_to_say(self):
        for text in ("", " ", "🎉", "…"):
            self.assertEqual(self.speaker.speak(text, VOICE, True)[1], [])


if __name__ == "__main__":
    unittest.main()
