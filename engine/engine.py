"""Kokoro speech with word timings, as a JSON-lines child process.

Reads one request per line on stdin, writes one reply per line on stdout:

    {"id": 1, "cmd": "speak", "text": "...", "voice": "bm_george"}
        -> {"id": 1, "audio": "<base64 pcm16 mono 24 kHz>", "words": [[start, end, t0, t1], ...]}
    {"id": 2, "cmd": "fetch", "url": "https://..."}
        -> {"id": 2, "title": "...", "text": "..."}

`start` and `end` are UTF-16 offsets into `text`, so the Swift side can use
them as an NSRange. `t0` and `t1` are seconds into the audio.

Kokoro already predicts how many 25 ms frames each phoneme lasts, but the
published ONNX file does not expose it. `model_with_durations` adds that tensor
as a second output. Misaki gives one phoneme string per written word, so a
word's time is the sum of its phonemes' frames.
"""

import base64
import json
import re
import sys
import threading
import traceback
from pathlib import Path

import numpy as np

# Shared with the Jarvis listener, which downloads the same two files.
KOKORO_DIR = Path.home() / ".cache" / "kokoro"
CACHE_DIR = Path.home() / ".cache" / "glowworm"
DURATIONS_TENSOR = "/encoder/Clip_output_0"
SAMPLE_RATE = 24000
SAMPLES_PER_FRAME = 600
# Measured on three voices: sound starts 10-85 ms before the predicted frame.
LEAD_SECONDS = 0.04
MAX_PHONEMES = 510  # the model's context, minus the start and end pad

VOCAB = json.loads((Path(__file__).parent / "vocab.json").read_text())


def model_with_durations() -> Path:
    source = KOKORO_DIR / "kokoro-v1.0.onnx"
    target = CACHE_DIR / "kokoro-v1.0-durations.onnx"
    if not target.exists():
        import onnx

        model = onnx.load(source)
        model.graph.output.append(
            onnx.helper.make_tensor_value_info(DURATIONS_TENSOR, onnx.TensorProto.FLOAT, None)
        )
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        partial = target.with_suffix(".partial")
        onnx.save(model, partial)
        partial.rename(target)
    return target


class Speaker:
    def __init__(self) -> None:
        import onnxruntime
        from misaki import en, espeak

        self.session = onnxruntime.InferenceSession(
            str(model_with_durations()), providers=["CPUExecutionProvider"]
        )
        self.voices = np.load(KOKORO_DIR / "voices-v1.0.bin")
        self.g2p = {
            british: en.G2P(
                trf=False, british=british, fallback=espeak.EspeakFallback(british=british)
            )
            for british in (True, False)
        }

    def speak(self, text: str, voice: str) -> tuple[np.ndarray, list[list[float]]]:
        """Audio for `text`, and [start, end, t0, t1] for each spoken word."""
        text = one_line(text)
        # preprocess would drop [label](target) markup and shift every offset.
        _, tokens = self.g2p[voice.startswith("b")](text, preprocess=False)
        spans = token_spans(text, tokens)
        audio: list[np.ndarray] = []
        words: list[list[float]] = []
        clock = 0.0
        for chunk in chunks(list(zip(tokens, spans))):
            samples, timed = self._speak_chunk(chunk, voice)
            words += [[start, end, clock + t0, clock + t1] for start, end, t0, t1 in timed]
            audio.append(samples)
            clock += len(samples) / SAMPLE_RATE
        samples = np.concatenate(audio) if audio else np.zeros(0, np.float32)
        return samples, words

    def _speak_chunk(self, chunk, voice: str):
        ids: list[int] = []
        owners = []  # (span, first id, one past last id)
        for token, span in chunk:
            first = len(ids)
            ids += phoneme_ids(token)
            owners.append((span, first, len(ids)))
            if token.whitespace:
                ids.append(VOCAB[" "])
        if not ids:
            return np.zeros(0, np.float32), []
        audio, frames = self.session.run(
            None,
            {
                "tokens": np.array([[0, *ids, 0]], np.int64),
                "style": self.voices[voice][len(ids) - 1],
                "speed": np.ones(1, np.float32),
            },
        )
        audio, frames = audio.reshape(-1), frames.reshape(-1)
        if len(frames) != len(ids) + 2 or int(frames.sum()) * SAMPLES_PER_FRAME != len(audio):
            raise RuntimeError("the model's durations do not add up to its audio")
        # edges[k] is when id k starts; frames[0] is the leading pad.
        edges = np.cumsum(frames) * SAMPLES_PER_FRAME / SAMPLE_RATE - LEAD_SECONDS
        edges = np.maximum(edges, 0)
        timed = [
            [*span, float(edges[first]), float(edges[last])]
            for span, first, last in owners
            if span and last > first
        ]
        return audio, timed


def one_line(text: str) -> str:
    """Same length, so offsets still hold; misaki fuses words across tabs and newlines."""
    return re.sub(r"\s", " ", text)


def phoneme_ids(token) -> list[int]:
    # One token past the limit (a very long URL) is cut rather than failing the sentence.
    return [VOCAB[p] for p in token.phonemes or "" if p in VOCAB][: MAX_PHONEMES - 1]


def token_spans(text: str, tokens) -> list[tuple[int, int] | None]:
    """UTF-16 range of each token in `text`; None for punctuation and lost tokens."""
    spans = []
    position = 0
    for token in tokens:
        word = token.text.strip()
        start = text.find(word, position)
        # Only whitespace may sit between two tokens. Anything else means misaki
        # rewrote the text, and a later match would highlight the wrong word.
        if start < 0 or text[position:start].strip():
            spans.append(None)
            continue
        position = start + len(word)
        if any(c.isalnum() for c in word):
            spans.append((utf16_length(text[:start]), utf16_length(text[:position])))
        else:
            spans.append(None)
    return spans


def utf16_length(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


def chunks(pairs):
    """Split at the last clause break, or failing that any word, under the limit."""
    chunk, size, after_break = [], 0, 0
    for pair in pairs:
        cost = len(phoneme_ids(pair[0])) + 1
        if size + cost > MAX_PHONEMES and chunk:
            cut = after_break or len(chunk)
            yield chunk[:cut]
            chunk = chunk[cut:]
            size = sum(len(phoneme_ids(token)) + 1 for token, _ in chunk)
            after_break = 0
        chunk.append(pair)
        size += cost
        if pair[0].text in {",", ";", ":", "—", ".", "!", "?"}:
            after_break = len(chunk)
    if chunk:
        yield chunk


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
    reply({"id": 0, "voices": sorted(v for v in speaker.voices.files if v[:2] in VOICE_PREFIXES)})

    def speak(request: dict) -> dict:
        samples, words = speaker.speak(request["text"], request["voice"])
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


VOICE_PREFIXES = {"af", "am", "bf", "bm"}  # the English voices

if __name__ == "__main__":
    main()
