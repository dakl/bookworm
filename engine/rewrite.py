"""Writes a sentence the way it is read aloud: "7.4 V" becomes "seven point four volts".

A small local model made for this does the writing, and `guarded` undoes every change that
does not touch a number, a symbol or a known abbreviation. A sentence with none
of those is never sent to the model.
"""

import copy
import re
import shutil
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple

import markers

MODEL = "TontaubeAI/TontaubeV1-Verbalizer"
REVISION = "723c9bf571e65880e2bb04d96cabce96ba99690f"  # v1.1.0
BITS = 6  # with 4 the model forgets its task: 3 of 46 test sentences right, instead of 43
MODEL_DIR = Path.home() / ".cache" / "glowworm" / f"verbalizer-{REVISION[:7]}-{BITS}bit"
MAX_TOKENS = 400
MAX_LETTERS = 120  # the voice babbles through a longer "word", such as a block of base64

# Word for word what the model was trained with, as are the tags.
INSTRUCTION = (
    "You are a text normalizer. Convert the provided text into its natural spoken form. "
    "Keep random looking strings/un-normalizable strings as they are.\n"
    "For example: Expand all numbers and special chars into words. "
    "Convert spelled out terms/initialism to full uppercase version "
    "(F.B.I \u2192 FBI, http \u2192 HTTP), and acronyms to normal capitalized words "
    "(NASA \u2192 Nasa).\n"
    "Convert symbols to words ($ \u2192 dollars, % \u2192 percent, @ \u2192 at, "
    "\u00b1 \u2192 plus or minus). Convert dates and times to spoken form.\n"
    "Never expand initialisms/acronyms into full words. Keep them as-is: "
    "VP stays VP, CEO stays CEO, US stays US, etc.\n"
    "Do not paraphrase or rephrase. Do not think. "
    "Output only the normalized spoken text, nothing else."
)
BEGIN, END = "<think></think><tool_call>", "</tool_call>"
INVISIBLE = re.compile("[\u00ad\u200b-\u200f\u202a-\u202e\u2060-\u2064\ufeff\ufe00-\ufe0f]")

ABBREVIATIONS = set(
    "fig figs eq eqs sec secs tab pp dr mr mrs st etc eg ie vs no ch et al approx".split()
)
UNITS = set(
    "V A W Wh Ah mAh mA mV kV kW mW Hz kHz MHz GHz Nm N m mm cm km m/s km/h kg g mg s ms "
    "°C °F K kB MB GB TB Ω kΩ µF nF pF mph".split()
)
MONTHS = set(
    "january february march april may june july august september october november december".split()
)
# Digits, signs, Greek letters, and brackets in a word, as in "F(x)".
SYMBOL = re.compile(
    r"[0-9<>%$£€^=/&+±×÷°µ·†ˆ˜þ¼-¾\u0370-\u03ff\u2070-\u209f\u2190-\u22ff\u25e6]|\w[(\[{]"
)
ROMAN = re.compile(r"[IVX]{2,}")
CITATION = re.compile(r"\[[^\[\]]*\d[^\[\]]*\]\)?[.,;:]?")
AUTHOR_YEAR = re.compile(r"\([^()]*\b(?:19|20)\d\d[a-z]?\)")


class Piece(NamedTuple):
    """Words to speak, and the part of the sentence they stand for."""

    spoken: str
    start: int
    end: int
    rewritten: bool


def downloaded() -> Path:
    if not MODEL_DIR.exists():
        from huggingface_hub import snapshot_download
        from mlx_lm import convert

        # The published model is 3.4 GB; only the small copy is kept.
        original = MODEL_DIR.with_suffix(".download")
        partial = MODEL_DIR.with_suffix(".partial")
        shutil.rmtree(partial, ignore_errors=True)  # convert will not write over one
        snapshot_download(
            MODEL, revision=REVISION, local_dir=original, allow_patterns=["*.json", "*.safetensors"]
        )
        convert(str(original), mlx_path=str(partial), quantize=True, q_bits=BITS)
        partial.rename(MODEL_DIR)
        shutil.rmtree(original)
    return MODEL_DIR


class Rewriter:
    def __init__(self) -> None:
        # MLX wants every call from the thread that loaded the model.
        self.thread = ThreadPoolExecutor(1)
        self.loading = None  # the model takes 1.3 GB, so it waits for the first request that wants it

    def _load(self) -> None:
        import mlx.core as mx
        from mlx_lm import load
        from mlx_lm.models.cache import make_prompt_cache

        path = downloaded()
        mx.set_cache_limit(64 << 20)
        self.model, self.tokenizer = load(str(path))
        self.begin = self._encode(BEGIN)
        self.stops = {*self._encode(END), *self.tokenizer.eos_token_ids}
        # The instruction is the same each time: run it once and keep the state.
        self.state = make_prompt_cache(self.model)
        self.model(mx.array([self._encode(INSTRUCTION)]), cache=self.state)
        mx.eval([layer.state for layer in self.state])

    def _encode(self, text: str) -> list[int]:
        return self.tokenizer.encode(text, add_special_tokens=False)

    def _generate(self, sentence: str) -> str:
        import mlx.core as mx
        from mlx_lm.generate import generate_step

        written = INVISIBLE.sub("", sentence).strip()
        # The model was trained with one token for each digit.
        tokens = [t for part in re.findall(r"\d|\D+", written) for t in self._encode(part)]
        reply: list[int] = []
        for token, _ in generate_step(
            mx.array(tokens + self.begin),
            self.model,
            max_tokens=MAX_TOKENS,
            prompt_cache=copy.deepcopy(self.state),
        ):
            if token in self.stops:
                # It copies a long number between marks, for `markers` to write out.
                return markers.expand_copied(written, self.tokenizer.decode(reply)) or sentence
            reply.append(token)
        return sentence  # cut off: the missing words must not be lost

    def rewrite(self, sentence: str) -> list[Piece]:
        if self.loading is None:
            self.loading = self.thread.submit(self._load)
        if not any(changeable(written_words(sentence))):
            return as_written(sentence)
        self.loading.result()
        return guarded(sentence, self.thread.submit(self._generate, sentence).result())


def as_written(sentence: str) -> list[Piece]:
    return guarded(sentence, sentence)


def written_words(sentence: str) -> list[re.Match]:
    return list(re.finditer(r"\S+", sentence))


def changeable(words: list[re.Match]) -> list[bool]:
    """Which words the model may rewrite. A unit or month counts only after a number."""
    allowed = []
    for i, word in enumerate(words):
        text = word.group()
        after_number = i > 0 and words[i - 1].group()[-1].isdigit()
        allowed.append(
            bool(SYMBOL.search(text))
            or key(text) in ABBREVIATIONS
            or bool(ROMAN.fullmatch(text.strip(".,;:()")))
            or (after_number and (text.strip(".,;)") in UNITS or key(text) in MONTHS))
        )
    return allowed


def guarded(sentence: str, rewritten: str) -> list[Piece]:
    new = rewritten.split()
    said = {key(word) for word in new}
    gone = left_out(sentence, said)
    old = [word for word in written_words(sentence) if word.start() not in gone]
    allowed = changeable(old)
    pieces: list[Piece] = []

    def keep(first: int, last: int) -> None:
        for w in old[first:last]:
            pieces.append(Piece(w.group()[:MAX_LETTERS], w.start(), w.end(), False))

    for same, a0, a1, b0, b1 in joined(hunks([key(w.group()) for w in old], [key(w) for w in new])):
        spoken = " ".join(new[b0:b1])
        if same:
            keep(a0, a1)
        elif not spoken:
            if not CITATION.fullmatch(" ".join(w.group() for w in old[a0:a1])):
                keep(a0, a1)
        elif a1 > a0 and any(allowed[a0:a1]) and all_said(
            [key(w.group()) for w, free in zip(old[a0:a1], allowed[a0:a1]) if not free], new[b0:b1]
        ):
            pieces.append(Piece(spoken, old[a0].start(), old[a1 - 1].end(), True))
        elif a1 == a0 + 1 and re.fullmatch(r"[A-Za-z] [a-z]{2,}", spoken) and key(spoken) == key(old[a0].group()):
            pieces.append(Piece(spoken, old[a0].start(), old[a0].end(), True))  # "Fmust"
        elif a1 == a0 and a0 and allowed[a0 - 1]:
            pieces.append(Piece(spoken, old[a0 - 1].start(), old[a0 - 1].end(), True))
        elif a1 == a0 and a0 < len(old) and allowed[a0]:
            pieces.append(Piece(spoken, old[a0].start(), old[a0].end(), True))
        else:
            keep(a0, a1)
    for i, piece in enumerate(pieces):
        # A citation that is left out does not take the comma or full stop after it along.
        following = pieces[i + 1].start if i + 1 < len(pieces) else len(sentence)
        lost = sentence[piece.end : following].strip()
        if lost[-1:] and lost[-1] in ".,;:!?" and piece.spoken[-1] not in ".,;:!?":
            pieces[i] = piece._replace(spoken=piece.spoken + lost[-1])
    return pieces


def joined(hunks) -> list[tuple]:
    """Added words go with the change next to them.

    "[11, 42] and so" has one "and", and "references eleven and forty-two and so" has two. With
    the wrong two matched, "forty-two and" is left on its own, and would be lost.
    """
    result: list[tuple] = []
    for hunk in hunks:
        added = not hunk[0] and hunk[1] == hunk[2]
        # At most three unchanged words between the two.
        back = next((i for i in range(1, min(4, len(result)) + 1) if not result[-i][0]), None)
        if back and (added or result[-back][1] == result[-back][2]) and not hunk[0]:
            first = result[-back]
            result[-back:] = [(False, first[1], hunk[2], first[3], hunk[4])]
        else:
            result.append(hunk)
    return result


def left_out(sentence: str, said: set[str]) -> set[int]:
    """Where the words of "(Le and Mikolov, 2014)" start, if the model left the authors out.

    Done before the words are compared, or its "and" is taken for another one.
    """
    starts = set()
    for citation in AUTHOR_YEAR.finditer(sentence):
        names = [key(name) for name in re.findall(r"[A-Z]\w+", citation.group())]
        if names and not said & set(names):
            starts |= {
                w.start() for w in written_words(sentence) if citation.start() <= w.start() < citation.end()
            }
    return starts


def all_said(plain: list[str], spoken: list[str]) -> bool:
    """Whether the plain words are still there, in order: "StyleTTS" may be said "Style TTS"."""
    keys = [key(word) for word in spoken]
    position = 0
    for word in filter(None, plain):
        ends = (
            (i, j)
            for i in range(position, len(keys))
            for j in range(i + 1, min(i + 6, len(keys)) + 1)
            if "".join(keys[i:j]) == word
        )
        found = next(ends, None)
        if found is None:
            return False
        position = found[1]
    return True


def key(word: str) -> str:
    return re.sub(r"[\W_]", "", word.lower())


def hunks(old: list[str], new: list[str]):
    """(same, old start, old end, new start, new end) from a longest common subsequence.

    difflib will not do: it takes the longest block first, and then pairs the
    wrong numbers in a sentence that has two dates.
    """
    n, m = len(old), len(new)
    longest = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            if old[i] == new[j]:
                longest[i][j] = 1 + longest[i + 1][j + 1]
            else:
                longest[i][j] = max(longest[i + 1][j], longest[i][j + 1])
    result = []
    i = j = a0 = b0 = 0
    while i < n and j < m:
        if old[i] == new[j]:
            if a0 < i or b0 < j:
                result.append((False, a0, i, b0, j))
            result.append((True, i, i + 1, j, j + 1))
            i, j = i + 1, j + 1
            a0, b0 = i, j
        elif longest[i + 1][j] >= longest[i][j + 1]:
            i += 1
        else:
            j += 1
    if a0 < n or b0 < m:
        result.append((False, a0, n, b0, m))
    return result
