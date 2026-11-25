"""Pocket TTS speech with word timings, as a JSON-lines child process.

Reads one request per line on stdin, writes one reply per line on stdout:

    {"id": 1, "cmd": "speak", "text": "...", "voice": "peter_yearsley",
     "spell_out": true}
        -> {"id": 1, "audio": "<base64 pcm16 mono 24 kHz>", "words": [[start, end, t0, t1], ...]}
    {"id": 2, "cmd": "fetch", "url": "https://..."}
        -> {"id": 2, "title": "...", "text": "..."}

`start` and `end` are UTF-16 offsets into `text`, so the Swift side can use
them as an NSRange. `t0` and `t1` are seconds into the audio.

With `spell_out`, the text is first written out in words (see rewrite.py), so
"7.4 V" is one range with four spoken words. Pocket TTS does not report word times, but one of
its attention heads follows the text as it speaks; `Listener` reads that head.
"""

import base64
import json
import re
import sys
import threading
import traceback
from difflib import SequenceMatcher

import numpy as np

import rewrite

SAMPLE_RATE = 24000
FRAME_SECONDS = 0.08
# Of the English model's 6 x 16 heads, the one that follows the text: word
# starts are 33 ms from Whisper's on average (161 words).
LAYER, HEAD = 3, 8
MAX_STEP = 3  # tokens per frame; a short one can fall between two frames

VOICES = sorted(
    "alba anna azelma bill_boerst caro_davy charles cosette eponine eve fantine george jane "
    "jean javert marius mary michael paul peter_yearsley stuart_bell vera".split()
)
WORD = re.compile(r"[^\s—…]*\w[^\s—…]*")


class Speaker:
    def __init__(self) -> None:
        from pocket_tts import TTSModel

        self.rewriter = rewrite.Rewriter()
        self.model = TTSModel.load_model()
        self.listener = Listener(self.model)
        self.voices: dict[str, dict] = {}

    def speak(
        self, text: str, voice: str, spell_out: bool
    ) -> tuple[np.ndarray, list[list[float]]]:
        """Audio for `text`, and [start, end, t0, t1] for each written word."""
        pieces = self.rewriter.rewrite(text) if spell_out else rewrite.as_written(text)
        spoken, sources = spoken_words(pieces)
        if not sources:
            return np.zeros(0, np.float32), []
        if voice not in self.voices:
            self.voices[voice] = self.model.get_state_for_audio_prompt(voice)
        self.listener.chunks.clear()
        audio: list[np.ndarray] = []
        seconds: dict[int, float] = {}  # of each chunk the model split the text into
        for part in self.model.generate_audio_stream(self.voices[voice], spoken):
            audio.append(part.numpy().reshape(-1))
            chunk = len(self.listener.chunks) - 1
            seconds[chunk] = seconds.get(chunk, 0) + len(audio[-1]) / SAMPLE_RATE
        timed: list[tuple[str, float, float]] = []
        clock = 0.0
        for number, chunk in enumerate(self.listener.chunks):
            length = seconds.get(number, 0)
            timed += [
                (word, clock + min(t0, length), clock + min(t1, length))
                for word, t0, t1 in self.listener.words(chunk)
            ]
            clock += length
        return np.concatenate(audio), written_times(text, sources, timed)


class Chunk:
    def __init__(self, text: str) -> None:
        self.text = text
        self.keys = None  # [token, head, dim]
        self.queries: list = []  # one [1, head, dim] per frame


class Listener:
    """Notes what the model's text-following head looks at while the model speaks."""

    def __init__(self, model) -> None:
        conditioner = model.flow_lm.conditioner
        self.tokenizer = conditioner.tokenizer.tokenizer
        self.chunks: list[Chunk] = []
        prepare = conditioner.prepare

        def noted_prepare(text):
            self.chunks.append(Chunk(text))
            return prepare(text)

        def note(_module, _inputs, outputs):
            queries, keys = outputs
            chunk = self.chunks[-1]
            if chunk.keys is None:  # the text goes in at once, before the first frame
                chunk.keys = keys[0, :, HEAD].clone()
            else:
                chunk.queries.append(queries[0, :, HEAD].clone())

        conditioner.prepare = noted_prepare
        attention = model.flow_lm.transformer.layers[LAYER].self_attn
        # Each layer gets its own rotary embedding, so the hook hears this layer only.
        attention.rope = type(attention.rope)(attention.rope.max_period)
        attention.rope.register_forward_hook(note)

    def words(self, chunk: Chunk) -> list[tuple[str, float, float]]:
        import torch

        if not chunk.queries:
            return []
        queries = torch.cat(chunk.queries)
        scores = torch.log_softmax(queries @ chunk.keys.T / queries.shape[-1] ** 0.5, dim=-1)
        path = forward_path(scores.numpy())
        offsets = self.tokenizer.encode(chunk.text).offsets
        timed = []
        for match in WORD.finditer(chunk.text):
            tokens = [
                i for i, (a, b) in enumerate(offsets) if a < match.end() and b > match.start()
            ]
            frames = np.flatnonzero(np.isin(path, tokens))
            if len(frames):
                timed.append(
                    (
                        match.group(),
                        float(frames[0] * FRAME_SECONDS),
                        float((frames[-1] + 1) * FRAME_SECONDS),
                    )
                )
        return timed


def forward_path(scores: np.ndarray) -> np.ndarray:
    """The token of each frame, on the best path that never moves back through the text."""
    frames, tokens = scores.shape
    best = np.full(tokens, -np.inf)
    best[:MAX_STEP] = scores[0, :MAX_STEP]
    steps = np.zeros((frames, tokens), int)
    for frame in range(1, frames):
        options = np.full((MAX_STEP + 1, tokens), -np.inf)
        for step in range(min(MAX_STEP + 1, tokens)):
            options[step, step:] = best[: tokens - step]
        steps[frame] = options.argmax(0)
        best = options.max(0) + scores[frame]
    path = [int(best.argmax())]
    for frame in range(frames - 1, 0, -1):
        path.append(path[-1] - steps[frame, path[-1]])
    return np.array(path[::-1])


def spoken_words(pieces: list[rewrite.Piece]) -> tuple[str, list[tuple[str, int, int]]]:
    """The text to speak, and each of its words with the range it stands for."""
    sources = []
    for piece in pieces:
        for match in WORD.finditer(piece.spoken):
            start, end = piece.start, piece.end
            if not piece.rewritten:
                start, end = piece.start + match.start(), piece.start + match.end()
            sources.append((match.group(), start, end))
    return " ".join(piece.spoken for piece in pieces), sources


def written_times(text, sources, timed) -> list[list[float]]:
    """[start, end, t0, t1] for each written range that was heard.

    Matched by letter, not by word: the model's chunks can split a word, as in "example. com".
    """
    said = [(letter, i) for i, word in enumerate(sources) for letter in rewrite.key(word[0])]
    heard = [(letter, i) for i, word in enumerate(timed) for letter in rewrite.key(word[0])]
    matcher = SequenceMatcher(None, [x for x, _ in said], [x for x, _ in heard], autojunk=False)
    times: dict[tuple[int, int], list[float]] = {}  # several spoken words can share one range
    for block in matcher.get_matching_blocks():
        for (_, source), (_, word) in zip(
            said[block.a : block.a + block.size], heard[block.b : block.b + block.size]
        ):
            _, start, end = sources[source]
            _, t0, t1 = timed[word]
            times.setdefault((start, end), [t0, t1])[1] = t1
    words = []
    for (start, end), (t0, t1) in times.items():
        first, last = trimmed(text, start, end)
        words.append([utf16_length(text[:first]), utf16_length(text[:last]), t0, t1])
    return words


def trimmed(text: str, start: int, end: int) -> tuple[int, int]:
    """Without the quotes, brackets and stops around a word."""
    edge = " .,;:!?…()[]{}\"'“”‘’«»*_"
    word = text[start:end]
    if not word.strip(edge):
        return start, end
    return start + len(word) - len(word.lstrip(edge)), end - (len(word) - len(word.rstrip(edge)))


def utf16_length(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


def fetch(url: str) -> dict:
    import trafilatura

    page = trafilatura.fetch_url(url)
    if page is None:
        raise RuntimeError("the page could not be downloaded")
    text = trafilatura.extract(page, include_comments=False, include_tables=False)
    if not text:
        raise RuntimeError("no article text found on that page")
    metadata = trafilatura.extract_metadata(page)
    return {"title": (metadata and metadata.title) or url, "text": text}


def main() -> None:
    # Libraries print to stdout; keep it for replies only.
    replies, sys.stdout = sys.stdout, sys.stderr
    lock = threading.Lock()

    def reply(message: dict) -> None:
        with lock:
            replies.write(json.dumps(message) + "\n")
            replies.flush()

    def run(request: dict, work) -> None:
        try:
            reply({"id": request["id"], **work()})
        except Exception as error:
            traceback.print_exc()
            reply({"id": request["id"], "error": str(error) or type(error).__name__})

    speaker = Speaker()
    reply({"id": 0, "voices": VOICES})

    def speak(request: dict) -> dict:
        samples, words = speaker.speak(request["text"], request["voice"], request["spell_out"])
        pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
        return {"audio": base64.b64encode(pcm).decode(), "words": words}

    for line in sys.stdin:
        request = json.loads(line)
        if request["cmd"] == "speak":
            run(request, lambda: speak(request))
        else:  # a slow site must not hold up the speech
            threading.Thread(
                target=run, args=(request, lambda url=request["url"]: fetch(url)), daemon=True
            ).start()


if __name__ == "__main__":
    main()
