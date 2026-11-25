"""Writes a sentence the way it is read aloud: "7.4 V" becomes "seven point four volts".

A small local model does the rewriting, and `guarded` undoes every change that
does not touch a number, a symbol or a known abbreviation. A sentence with none
of those is never sent to the model.
"""

import copy
import re
from concurrent.futures import ThreadPoolExecutor
from typing import NamedTuple

MODEL = "mlx-community/Qwen3.5-2B-4bit"
REVISION = "674aaa7240b91e8012fcad5d791b7dfe5ba90207"
MAX_TOKENS = 200
MAX_LETTERS = 120  # the voice babbles through a longer "word", such as a block of base64

INSTRUCTION = (
    "Rewrite the sentence exactly as a person would read it aloud. Write numbers, dates, "
    "units, symbols and abbreviations as words. Keep every other word the same. "
    "Output only the sentence."
)
EXAMPLES = [
    (
        "The race starts on 7 April 2019.",
        "The race starts on the seventh of April twenty nineteen.",
    ),
    (
        "The battery gives 3.7 V and weighs 48 g.",
        "The battery gives three point seven volts and weighs forty-eight grams.",
    ),
    (
        "He walked home slowly, without a word.",
        "He walked home slowly, without a word.",
    ),
    (
        "It cost $32.50, up 8% (q < 0.05).",
        "It cost thirty-two dollars and fifty cents, up eight percent (q less than zero point zero five).",
    ),
    (
        "See Tab. 2 and Figs. 4–5 at 16:40.",
        "See table two and figures four to five at sixteen forty.",
    ),
    (
        "We used 2e-5 for 5k steps in version 1.4.2.",
        "We used two times ten to the minus five for five thousand steps in version one point four point two.",
    ),
    (
        "Louis XIV met Mrs. Lee on Elm St. near St. Paul.",
        "Louis the fourteenth met missus Lee on Elm street near saint Paul.",
    ),
    (
        "The 1960s rate was 60 mph, i.e. 2/m of it.",
        "The nineteen sixties rate was sixty miles per hour, that is, two over m of it.",
    ),
    (
        "On June 9 the flow was 0.8 m/s at 12 °C.",
        "On June ninth the flow was zero point eight meters per second at twelve degrees Celsius.",
    ),
    (
        "A 22 kΩ resistor and a 47 nF capacitor draw 1.8 mA.",
        "A twenty-two kiloohm resistor and a forty-seven nanofarad capacitor draw one point eight milliamps.",
    ),
    (
        "Eq. 2 in Sec. 3.1 (pp. 10–12) needs 10^9 steps.",
        "Equation two in section three point one (pages ten to twelve) needs ten to the nine steps.",
    ),
    (
        "The pack holds 8.1 Ah, 60 Wh and 1.2 Nm.",
        "The pack holds eight point one amp hours, sixty watt hours and one point two newton meters.",
    ),
    (
        "Dr. Lund paid €2,310.75 at 08:20 on the 5th.",
        "Doctor Lund paid two thousand three hundred ten euros and seventy-five cents at eight twenty on the fifth.",
    ),
    (
        "It is y ≤ 4, ±2%, or a 2:1 split, e.g. for 7B models.",
        "It is y less than or equal to four, plus or minus two percent, or a two to one split, for example for seven billion models.",
    ),
    (
        "Mr. Bell read Richard III, act II, etc. to them.",
        "Mister Bell read Richard the third, act two, et cetera to them.",
    ),
    (
        "Cut a 3 × 6 cm piece at 250 kHz from the 64 kB file.",
        "Cut a three by six centimeter piece at two hundred fifty kilohertz from the sixty-four kilobyte file.",
    ),
    (
        "Plan B and plan C were dropped, she said.",
        "Plan B and plan C were dropped, she said.",
    ),
]

ABBREVIATIONS = set(
    "fig figs eq eqs sec secs tab pp dr mr mrs st etc eg ie vs no ch".split()
)
UNITS = set(
    "V A W Wh Ah mAh mA mV kV kW mW Hz kHz MHz GHz Nm N m mm cm km m/s km/h kg g mg s ms "
    "°C °F K kB MB GB TB Ω kΩ µF nF pF mph".split()
)
MONTHS = set(
    "january february march april may june july august september october november december".split()
)


class Piece(NamedTuple):
    """Words to speak, and the part of the sentence they stand for."""

    spoken: str
    start: int
    end: int
    rewritten: bool


class Rewriter:
    def __init__(self) -> None:
        # MLX wants every call from the thread that loaded the model.
        self.thread = ThreadPoolExecutor(1)
        self.loading = None  # the model takes 1 GB, so it waits for the first request that wants it

    def _load(self) -> None:
        import mlx.core as mx
        from huggingface_hub import snapshot_download
        from huggingface_hub.errors import LocalEntryNotFoundError
        from mlx_lm import load
        from mlx_lm.models.cache import make_prompt_cache

        files = {"revision": REVISION, "allow_patterns": ["*.json", "*.safetensors", "*.jinja"]}
        try:  # without this the hub is asked on every start
            path = snapshot_download(MODEL, local_files_only=True, **files)
        except LocalEntryNotFoundError:
            path = snapshot_download(MODEL, **files)
        mx.set_cache_limit(64 << 20)
        self.model, self.tokenizer = load(path)
        # The instruction and examples are the same each time: run them once and keep the state.
        one, two = self._prompt("AAA one"), self._prompt("BBB two")
        self.shared = next(i for i, (a, b) in enumerate(zip(one, two)) if a != b)
        self.state = make_prompt_cache(self.model)
        self.model(mx.array([one[: self.shared]]), cache=self.state)
        mx.eval([layer.state for layer in self.state])

    def _prompt(self, sentence: str) -> list[int]:
        messages = [{"role": "system", "content": INSTRUCTION}]
        for written, spoken in EXAMPLES:
            messages.append({"role": "user", "content": written})
            messages.append({"role": "assistant", "content": spoken})
        messages.append({"role": "user", "content": sentence})
        return self.tokenizer.apply_chat_template(
            messages, add_generation_prompt=True, enable_thinking=False
        )

    def _generate(self, sentence: str) -> str:
        from mlx_lm import stream_generate

        tokens = self._prompt(sentence)[self.shared :]
        reply = ""
        for part in stream_generate(
            self.model,
            self.tokenizer,
            tokens,
            max_tokens=MAX_TOKENS,
            prompt_cache=copy.deepcopy(self.state),
        ):
            reply += part.text
        if part.finish_reason == "length":  # cut off: the missing words must not be lost
            return sentence
        return reply.split("<|")[0].strip()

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
            bool(re.search(r"[0-9<>≤≥±×°%$£€µΩ^=/]", text))
            or key(text) in ABBREVIATIONS
            or (after_number and (text.strip(".,;)") in UNITS or key(text) in MONTHS))
        )
    return allowed


def guarded(sentence: str, rewritten: str) -> list[Piece]:
    old, new = written_words(sentence), rewritten.split()
    allowed = changeable(old)
    pieces: list[Piece] = []

    def keep(first: int, last: int) -> None:
        pieces.extend(
            Piece(w.group()[:MAX_LETTERS], w.start(), w.end(), False) for w in old[first:last]
        )

    for same, a0, a1, b0, b1 in hunks([key(w.group()) for w in old], [key(w) for w in new]):
        if same or not new[b0:b1]:
            keep(a0, a1)
            continue
        spoken = " ".join(new[b0:b1])
        if a1 > a0 and all(allowed[a0:a1]):
            pieces.append(Piece(spoken, old[a0].start(), old[a1 - 1].end(), True))
        elif a1 == a0 and a0 and allowed[a0 - 1]:
            pieces.append(Piece(spoken, old[a0 - 1].start(), old[a0 - 1].end(), True))
        elif a1 == a0 and a0 < len(old) and allowed[a0]:
            pieces.append(Piece(spoken, old[a0].start(), old[a0].end(), True))
        else:
            keep(a0, a1)
    return pieces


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
