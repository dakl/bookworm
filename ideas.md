# Ideas from other read-aloud apps

On 2026-11-25 we read the source of five open-source apps that read text aloud and
highlight it: Readest, OpenReader, Lue, Speechfony and Thorium Reader. This file
lists what Glowworm could take from them. The paths in the other projects are from
shallow clones of that day.

Glowworm is already ahead on the hard parts:

- **Word timing.** Glowworm gets exact word times from the model itself: Kokoro's
  duration output, and Pocket TTS's text-following attention head. The others use
  Microsoft Edge word events, or Whisper alignment after the fact (OpenReader), or
  highlight whole sentences only. OpenReader's Kokoro timing is the same idea as
  `engine/kokoro.py`, not better.
- **PDF text.** No other app removes headers, joins line-end hyphens, and orders
  blocks as well as `PDFContent.swift`. OpenReader's layout model labels regions,
  but it takes reading order from the PDF's content stream.
- **What is spoken.** None of them has anything like the Claude script or the
  number spelling.

So the ideas below are mostly about playback, storage and file formats.

## What the apps look like

These screenshots come from each project's README.

### Readest

Mac app reading aloud. The grey band is the sentence being spoken, and the player
bar is at the bottom.

![Readest reading The Hobbit aloud](ideas/readest-tts.jpg)

### Lue

Terminal reader. Purple is the sentence, yellow is the word being spoken.

![Lue reading The Little Prince](ideas/lue.gif)

### Speechfony

Desktop app: drop a PDF or EPUB, then read along or export an MP3.

![Speechfony demo](ideas/speechfony.gif)

### Thorium Reader

Reading view of the Windows build. The project publishes no screenshot of
read-aloud.

![Thorium Reader reading Moby-Dick](ideas/thorium-reader.jpg)

### OpenReader

No screenshot is published. The README, repo and docs have none, and the demo
site is blocked outside the US.

## Licenses

| App | License | What we can take |
|-----|---------|------------------|
| Readest | AGPL-3.0 | Ideas only |
| foliate-js (Readest's book engine) | MIT | Code, with the notice |
| OpenReader | MIT | Code, with the notice |
| Lue | GPL-3.0 | Ideas only |
| Speechfony | MIT | Code, with the notice |
| Thorium Reader, r2-navigator-js | BSD-3-Clause | Code, with the notice |

Glowworm is Swift and Python, and most of these are TypeScript or Rust, so a
rewrite is usually simpler than a copy anyway.

## Ideas, best value for the work first

### 1. Shaped pauses between sentences

**Built** on 2026-11-25, in `Pauses.swift`, with the settings under Settings → Pauses.
It trims by the -46 dBFS threshold and not by word times. A measurement showed
that the word times do not mark the edges of the sound. Kokoro's last word can
end 0.4 s after the sound stops, or 0.13 s before it. Pocket TTS's first word
always starts at 0, and its last word always ends at the end of the clip.

**From:** Readest (`services/tts/gap.ts`, `pcm.ts`, `BufferedTTSClient.ts`). Lue
does a rougher version (`TTS_OVERLAP_SECONDS` in `config.py`).

**Now:** `Narrator.schedule` puts each clip straight after the last one, with the
silence the model added at both ends. A paragraph break sounds like any other
sentence break. `AVAudioUnitTimePitch` also shortens the pauses at high rates.

**Idea:**

- Cut each clip from a little before the first word's `t0` to a little after the
  last word's `t1`. Readest finds speech with a -46 dBFS threshold and keeps 20 ms
  before and 50 ms after. Glowworm already has the word times, so it needs no
  threshold.
- Add 0.15 s after a sentence and 0.3 s after a paragraph. Double it after `?`,
  `!` or `…`, also when a closing quote follows.
- At rate `r`, use `gap / r^0.6`, so the pauses shrink less than the speech.
- Fade the cut edges so they do not click.
- Give `Sentence` a flag for the end of a paragraph.

**Effort:** about half a day.

### 2. An audio cache on disk

**From:** Readest (`providers/cache.ts`, `sqliteCacheStore.ts`, `cacheSweep.ts`),
Speechfony (`src/lib/ttsCache.ts`, `resolveTtsPcm.ts`), OpenReader
(`compute-worker/src/storage/artifact-addressing.ts`).

**Now:** clips live in memory only. Each reopen or jump back makes the audio again.

**Idea:**

- Save each sentence's PCM and its word timings.
- Key on a hash of the spoken text, model, voice and spell-out flag. Leave the
  rate out: playback changes the rate, so one clip serves every rate. Use the
  spoken text and not a sentence number, because a script edit changes the text.
- Share requests in flight, so a prefetch and playback never make the same clip
  twice.
- Remove the least recently used documents to stay under a size limit. If the
  cache fails, make the audio as before.

**Effort:** about a day.

### 3. Audiobook export as .m4b with chapters

**From:** OpenReader (`jobs/playback/ffmpeg-export.ts`), Speechfony
(`src-tauri/src/lib.rs:657-790`, `synth_pool.rs`), Readest's background chapter
download (`TTSDownloader.ts`).

**Idea:** make every sentence into the cache (idea 2) in the background with
progress, then join the clips. AVFoundation (`AVAssetWriter`) writes AAC with
chapter marks from the headings, so no ffmpeg is needed.

**Effort:** about a day once the cache exists.

### 4. More file types

**Now:** the file picker allows PDF only (`GlowwormApp.swift:426`).

**DOCX, RTF, HTML, ODT, Markdown:** macOS reads these natively with
`NSAttributedString(url:options:documentAttributes:)` and
`AttributedString(markdown:)`. A few hours, no new dependency. Do not take Lue's
`python-docx` route.

**EPUB:** 1-2 days.

- Read `META-INF/container.xml`, then the OPF manifest and spine, so the chapters
  come in order. Lue's `content_parser.py:464-585` does this in about 40 lines with
  no dependency.
- Read the nav or NCX table of contents for chapter names. Lue skips this and
  names chapters after their first 60 characters.
- Skip what should not be read. Take the rules from Thorium's
  `r2-navigator-js/electron/renderer/common/dom-text-utils.ts`
  (`generateTtsQueue`, about line 390):
  - footnotes, endnotes, page breaks, note references, sidebars and annotations,
    by `epub:type` or `role="doc-*"`;
  - svg, img, script, del and s;
  - `hidden`, `aria-hidden="true"` and `display:none`.
- Read alternative text aloud: `aria-label` or `title` on page breaks and links,
  `alttext` on MathML.
- Keep `lang` per element, so a later change could switch voices.
- Send each chapter's paragraphs down the existing text path, so `sentences(in:)`
  and the script work unchanged.

The same skip rules also help web pages.

**Later:** EPUB 3 media overlays (SMIL) are human narration with exact times. A
SMIL `par` maps straight onto Glowworm's `[start, end, t0, t1]`. Thorium's
`r2-shared-js/models/media-overlay.ts` and `renderer/media-overlays.ts` show how.
Few books ship them.

### 5. A better time-left estimate

**From:** Readest (`ttsDuration.ts`, `SectionTimeline.ts`).

**Now:** `Narrator.pace` starts from a fixed guess on every launch and every voice
change (`Narrator.swift:226`).

**Idea:** save characters per second for each voice across sessions, as a running
total capped at one hour of audio, so the estimate does not jump. Build a timeline
from measured sentence durations, and let a rate change only rescale it. That also
gives NowPlaying an elapsed time and duration to seek with.

**Effort:** about an hour for the saved pace, a day for the timeline.

### 6. Fixed rules to skip citations and note markers

**From:** OpenReader (`packages/tts/src/speech-text.ts`, 135 lines), Readest
(`nodeFilter.ts`).

**Idea:**

- Drop numeric citations like `[1, 3–5]` and author-year citations, with a
  bracket-aware remover. OpenReader keeps a UTF-16 offset for each spoken unit,
  which fits the `Spoken` map in `Script.swift`.
- Drop superscripts that hold only digits or `*†‡§`, but keep "1st".

It costs no Claude call and gives the same result every time. It suits papers and
web pages. `PDFContentTests` says superscripts are kept today, so check what that
test wants first.

**Effort:** about half a day.

### 7. Run Kokoro on CoreML

**From:** Speechfony (`src-tauri/src/lib.rs:155-222`).

**Now:** `engine/kokoro.py` uses `CPUExecutionProvider` only.

**Idea:** try `["CoreMLExecutionProvider", "CPUExecutionProvider"]` and time the
first audio. Check that the added durations output still works, and whether CoreML
sends parts of the graph back to the CPU.

**Effort:** a few hours.

### 8. Pronunciation rules for speech only

**From:** Readest (`utils/proofread.ts`, the `onlyForTTS` rule type).

**Idea:** find-and-replace rules for names and acronyms, for one document or all,
applied only to the spoken text. They give the same result every time with no
model call, and they can produce the existing `Spoken` map so the highlight stays
right.

**Effort:** half a day to a day.

### 9. A sturdier word matcher

**From:** OpenReader (`mapWordsToSentenceOffsets` in
`inference/whisper/timestamps.ts`).

**Now:** `token_spans` in `kokoro.py` moves forward with `text.find`. After a
rewrite it marks a token as lost rather than guess, which is safe but drops
highlights.

**Idea:** anchor matching words with the longest common subsequence, and spread
the unmatched runs between the anchors.

**Effort:** small.

### 10. A parity test for the Kokoro export

**From:** OpenReader (`packaging/kokoro-onnx/export.py`).

**Idea:** check the ONNX file with the added output against the reference:
durations equal, audio length equal to the frame total, log spectrograms that
correlate closely. A cheap guard for `model_with_durations`.

**Effort:** small.

## Bigger ideas for later

- **A layout model to choose what to skip in PDFs.** OpenReader runs
  PP-DocLayoutV3 in ONNX (`inference/pdf/layout-model.ts`,
  `document-layout.ts`) and by default skips header, footer, footnote and
  vision_footnote regions. Use it as a second opinion for `withoutHeaders` and
  caption detection, for tables, formulas and footnotes. Keep Glowworm's own
  reading order. The weights are in a third-party Hugging Face repo
  (`Bei0001/PP-DocLayoutV3-ONNX`), and we did not check its license. 1-2 days.
- **Edge voices as a cloud model.** Lue's `lue/tts/edge_tts.py` uses the `edge-tts`
  package, which gives word offsets in 100 ns units. Free, with hundreds of voices,
  Swedish among them. But it is an unofficial service, it needs a network, it
  returns MP3, and its words have no text positions, so it needs a word aligner
  (see idea 9). 1-2 days.
- **Semantic search in a document.** Speechfony embeds sentence chunks and searches
  by cosine similarity (`src-tauri/src/embedding_index.rs`). `NLContextualEmbedding`
  could do it with no new dependency. 1-2 days, and of moderate value here.
- **Small views.** One word at a time, large and centred (Lue's display mode 3,
  `ui.py:231-290`), or a lyric-style view of the current sentence (Readest's
  `ttsLyrics.ts`). `currentWord` is already published, so each is a few hours.
- **Stop after failures.** Readest stops after three sentences in a row fail
  (`MAX_CONSECUTIVE_SKIPS`) instead of skipping on to the end of the book.
- **An iOS build.** OpenReader's Hugging Face repo
  `richardr1126/Kokoro-82M-OpenReader` holds Kokoro bundles for its iOS app. We
  did not check whether they return durations.

## Not worth taking

- Readest's own WSOLA time stretcher: `AVAudioUnitTimePitch` already does this.
- Whisper alignment: the attention head and Kokoro durations are more exact.
- Regex sentence splitters (Lue, Thorium): `NLTokenizer` with abbreviation joining
  is better.
- OpenReader's server stack (Next.js, NATS, S3): nothing of it fits a local app.
