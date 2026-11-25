"""Speech with word timings, as a JSON-lines child process.

Reads one request per line on stdin, writes one reply per line on stdout:

    {"id": 1, "cmd": "load", "model": "pocket"}
        -> {"id": 1, "voices": ["alba", ...]}
    {"id": 2, "cmd": "speak", "text": "...", "model": "pocket", "voice": "peter_yearsley",
     "spell_out": true}
        -> {"id": 2, "audio": "<base64 pcm16 mono 24 kHz>", "words": [[start, end, t0, t1], ...]}
    {"id": 3, "cmd": "fetch", "url": "https://..."}
        -> {"id": 3, "title": "...", "text": "..."}

`start` and `end` are UTF-16 offsets into `text`, so the Swift side can use
them as an NSRange. `t0` and `t1` are seconds into the audio.

One model is kept in memory at a time: the one of the last request.
"""

import base64
import gc
import json
import sys
import threading
import traceback

import numpy as np

SAMPLE_RATE = 24000


def load(model: str):
    # Imported here, because each brings its own large libraries.
    if model == "kokoro":
        from kokoro import Speaker
    elif model == "pocket":
        from pocket import Speaker
    else:
        raise RuntimeError(f"there is no voice model called {model}")
    return Speaker()


class Models:
    def __init__(self) -> None:
        self.name = None
        self.speaker = None

    def get(self, model: str):
        if model != self.name:
            self.name = self.speaker = None  # freed before the next one takes its memory
            gc.collect()
            self.speaker = load(model)
            self.name = model
        return self.speaker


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


def speak(models: Models, request: dict) -> dict:
    speaker = models.get(request["model"])
    samples, words = speaker.speak(request["text"], request["voice"], request["spell_out"])
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
    return {"audio": base64.b64encode(pcm).decode(), "words": words}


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
            reply({"id": request["id"], **work(request)})
        except Exception as error:
            traceback.print_exc()
            reply({"id": request["id"], "error": str(error) or type(error).__name__})

    models = Models()
    for line in sys.stdin:
        request = json.loads(line)
        if request["cmd"] == "speak":
            run(request, lambda request: speak(models, request))
        elif request["cmd"] == "load":
            run(request, lambda request: {"voices": models.get(request["model"]).names})
        else:  # a slow site must not hold up the speech
            threading.Thread(
                target=run, args=(request, lambda request: fetch(request["url"])), daemon=True
            ).start()


if __name__ == "__main__":
    main()
