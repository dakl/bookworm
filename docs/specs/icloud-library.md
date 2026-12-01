# Library in iCloud Drive

> Status: Draft · Author: Daniel (drafted by Claude Code) · Date: 2026-12-01

## Context

Bookworm only runs on the Mac. Its library sits in
`~/Library/Application Support/local.bookworm/` (`Library.swift:33`). That folder
holds `library.json` (position, progress and title for each document), copies of
web pages and web PDFs, and one `<id>.script.json` per document. Local PDFs are
not copied: the library saves an absolute `file://` path to them, and highlights
are written into the original file (`Highlights.swift:55`). Audio exists only in
memory. Each sentence is made when it is needed and is gone after playback
(`Narrator.swift:48`).

The goal is to continue a document on the iPhone from where the Mac left off,
and the other way round. The Mac keeps making all the audio, because the engine
(Kokoro/Pocket over ONNX and MLX) does not run on a phone. A later iPhone app
will read the same folder. That app is not part of this spec, but the folder
layout below is the contract it will read.

Constraints:

- No App Store submission. The phone side will be a personal install, so this
  spec does not depend on App Store features.
- The phone must be able to jump anywhere without first downloading the whole
  document's audio. A 10-hour book at ~32 kbps is about 140 MB, so audio is
  split into chunks that iCloud downloads one at a time when they are needed.

## Proposal

Move the library into a folder in iCloud Drive with one folder per document.
Each folder holds the original file, its position and, after an explicit
**Prepare for Phone** command, the audio for the whole document as ~5-minute
AAC chunks plus a manifest that maps each sentence and word to a chunk and a
time.

### Where

`~/Library/Mobile Documents/com~apple~CloudDocs/Bookworm/`, which shows up as
**iCloud Drive › Bookworm** in Finder and Files.

Bookworm is not sandboxed and is ad-hoc signed (`app/build.sh:26`), so it can
write there without an iCloud entitlement or a developer account. If that folder
does not exist (iCloud Drive is off), Bookworm uses the same layout under
Application Support, as today.

### Folder layout

```
Bookworm/
  <uuid>/                       one folder per document; the uuid never changes
    document.json               title, source, kind, hashes
    original.pdf | original.html
    script.json                 only when the document has a script
    positions/
      <device>.json             where each device last was
    audio/                      only after Prepare for Phone
      manifest.json
      0000-3fa2c1d9.m4a         chunk number + hash of what it contains
      0001-9b07e44a.m4a
      ...
```

**Why a uuid instead of today's content hash for the folder:** today's
document id is a hash of the file (`Library.swift:37`), so a highlight changes
the id, and `Library.rename` has to move files after it (`BookwormApp.swift:142`).
A folder that renames itself on every highlight would sync badly. The folder
gets a fixed uuid, and the hashes go in `document.json` instead.

#### `document.json`

```json
{
  "title": "On the Shortness of Life",
  "kind": "pdf",
  "source": "file:///Users/daniel/Downloads/seneca.pdf",
  "firstHash": "3fa2c1d9…",
  "hash": "77e0b1aa…",
  "opened": "2026-12-01T09:12:00Z"
}
```

- `kind`: `pdf` or `html`, which decides the extension of `original.*`.
- `source`: where it came from. Shown in the UI, never read from again.
- `firstHash`: the hash of the file as first opened. If you open the same file
  again from Downloads, it matches this document and opens the iCloud copy, with
  its highlights.
- `hash`: the hash of `original.*` now, after any highlights.

#### Local PDFs

When a local PDF is opened, it is copied into `original.pdf`. From then on
Bookworm reads and highlights the copy, and the original stays as it was. Web
pages and web PDFs are stored there as well, the same way they are copied today.

#### `positions/<device>.json`

```json
{ "sentence": 412, "character": 58210, "fraction": 0.31, "seconds": 36120,
  "updated": "2026-12-01T09:40:12Z", "device": "Daniel's MacBook Air" }
```

- Each device writes only its own file, so two devices never edit the same
  file, and iCloud never makes conflict copies.
- On open, the reader takes the file with the newest `updated`.
- `character` is today's document offset (`SavedDocument.position`), and
  `fraction` and `seconds` are what the sidebar shows today.
- `sentence` is the index into the manifest's sentences, so the phone can find
  the chunk without splitting the text itself. It is only meaningful when
  `audio/manifest.json` exists. Without one, `character` is the position.
- It is written whenever Bookworm saves a position today (`savePlace`), which is
  at most every 2 s during playback (`BookwormApp.swift:60`).

### Library list

There is no `library.json` any more. The sidebar lists the document folders,
newest position first. The 50-document limit goes (`Library.swift:19`): no
document is ever removed automatically.

To remove one, right-click its row in the sidebar (`Sidebar.swift:23`) and
choose **Remove from Library…**. A confirmation dialog follows, in the style of
the existing highlights prompt (`BookwormApp.swift:154`):

> **Remove “On the Shortness of Life”?**
> Its copy, highlights, place and phone audio are moved to the Trash.
> [Remove] [Cancel]

- **Remove** moves the whole document folder to the Trash
  (`FileManager.trashItem`). In iCloud Drive that is Recently Deleted, which
  keeps it for 30 days, so a mistake can be undone. The original file you first
  opened, for example in Downloads, is never touched.
- If the document is open, playback stops and the window shows no document.
- The phone drops the document once the folder is gone from iCloud Drive.

### Prepare for Phone

A menu command that makes the audio for the whole open document. Nothing is
rendered until you use it.

1. Take the sentences as the narrator has them, with the script applied
   (`Script.applied`).
2. Make each sentence with the current model, voice and spell-out setting,
   through the existing `SpeechEngine.speak`. Playback on the Mac goes first,
   and rendering runs between playback requests.
3. Group whole sentences into chunks of up to about 5 minutes. A chunk never
   splits a sentence.
4. Shape each clip as the narrator does: cut it to its speech
   (`Pauses.speech`, which drops the ~0.25 s of silence the models leave at each
   end), fade the edges, and put the pause after it (`Pauses.gap`, at rate 1).
   With pause shaping turned off, keep the clip whole and add no gap. That way a
   chunk is a plain audio file that plays straight through and sounds like the
   Mac. Record the `Pauses` settings in the manifest.
5. Encode each chunk as mono AAC in `.m4a` (24 kHz, ~32 kbps, ~1.2 MB per
   chunk) with `AVAudioFile`. No ffmpeg.
6. Write the chunks, then write `manifest.json` last.

Show progress (for example "Preparing for phone: 34%"), and allow cancelling.
Rendering can resume: a chunk whose name (number and hash) is already in the
folder is not made again.

**Chunk names are content hashes**, built from the spoken text of the chunk's
sentences plus model, voice and spell-out. A script edit or a voice change
therefore only replaces the chunks whose content changed. Chunks are never
rewritten in place. Chunks the new manifest no longer lists are deleted after
it has been written.

If the settings change after a render, the Mac shows "Phone audio is out of
date". The phone keeps playing the old audio until you prepare the document
again.

#### `audio/manifest.json`

```json
{
  "model": "kokoro", "voice": "bf_emma", "spellsOut": true,
  "sampleRate": 24000, "complete": true,
  "pauses": { "isShaped": true, "sentence": 0.15, "paragraph": 0.3, "longerAfterQuestions": true },
  "chunks": [
    { "file": "0000-3fa2c1d9.m4a", "duration": 298.4 }
  ],
  "sentences": [
    { "chunk": 0, "start": 0.0, "end": 4.21,
      "range": [0, 87], "speech": "The day is short.",
      "words": [[0, 3, 0.00, 0.21], [4, 3, 0.21, 0.48]] }
  ]
}
```

- `start`/`end`: seconds inside the chunk, pauses included.
- `range`: the document range of the sentence (UTF-16 location and length), as
  in `Sentence.range`.
- `words`: `[documentLocation, length, start, end]`, from the timings the engine
  already returns (`Reply.words`), moved to chunk time.
- `complete: false` while rendering is still running, so the phone knows the
  tail is missing.

### What the phone does with it (contract only)

- **Read:** `document.json`, `original.*`, `positions/*.json` and
  `audio/manifest.json`.
- **Write:** only `positions/<its device>.json`.
- **To resume:** take the newest position, find its sentence and from that its
  chunk, ask iCloud to download that chunk, and seek to the sentence's `start`.
  Fetch the next chunk ahead of time.
- **Speed:** the phone sets the playback rate itself. The pauses are fixed at
  rate 1 (see Open questions).

### Migration

On first launch with the new version, move each document in today's
`library.json` into a folder:

- original: from Bookworm's copy, or from the local file if it still exists
- script
- position, as `positions/<this Mac>.json`

Leave the old Application Support folder in place, renamed
`local.bookworm-before-icloud`. A document whose local PDF has disappeared is
moved without `original.pdf` and marked missing, as an unreadable entry would be
today.

### Changes in the code

| Where | Change |
|---|---|
| `Library.swift` | Folder per document, uuid ids, `positions/`, no `library.json`, no limit; `rename` only updates `hash`; `remove` moves a folder to the Trash |
| `Sidebar.swift` | Context menu with **Remove from Library…** and its confirmation dialog |
| `BookwormApp.swift` | Open local PDFs from the iCloud copy; Prepare for Phone menu command |
| New `PhoneAudio.swift` | Render queue, chunking, AAC encoding, manifest |
| `Narrator.swift` | Expose sentences, clips and pause gaps for the render. Playback itself does not change |
| Tests | Layout round trip, migration, chunk grouping, manifest times against summed clip lengths, resume skipping existing chunks |

## Answered questions

Researched 2026-12-01. "Settled" means from the code or Apple's docs; "test"
means it still needs one run on real hardware.

**Pauses at other speeds (settled: bake them, at a small cost).** The Mac plays
a gap as `gap / r^0.6` (`Pauses.heard`). A baked gap played at rate `r` lasts
`gap / r`. With the default pauses (`Pauses.swift:6`):

| Pause | Mac at 1.5× | Chunk at 1.5× | Mac at 2× | Chunk at 2× |
|---|---|---|---|---|
| Sentence, 0.15 s | 0.118 s | 0.100 s | 0.099 s | 0.075 s |
| Paragraph, 0.3 s | 0.235 s | 0.200 s | 0.198 s | 0.150 s |
| After `?`, 0.6 s | 0.470 s | 0.400 s | 0.396 s | 0.300 s |

The phone's pauses are 20–100 ms shorter than the Mac's. Adding the gaps on the
phone instead would mean scheduling each sentence separately (the Mac's
`AVAudioEngine` approach) in place of one player per chunk. Bake them. If 2×
sounds rushed, bake at the rate you usually listen at.

**Which folder the phone can open (settled, one test).** A document picker can
pick a folder from iOS 13 on. It returns a security-scoped URL, and files listed
from that folder inherit its access. Apple documents saving the URL as a bookmark
and resolving it on a later launch ([Providing access to
directories](https://developer.apple.com/documentation/uikit/providing-access-to-directories)).
No iCloud entitlement is involved, so `iCloud Drive/Bookworm` stays the path,
and no developer account is needed for this part. Apple forum answers disagree
about whether such bookmarks survive relaunches
([1](https://developer.apple.com/forums/thread/766646),
[2](https://developer.apple.com/forums/thread/797469?page=2)). **Test:** pick the
folder, quit the app, relaunch, and read a file. On the phone, read files through
`NSFileCoordinator`, which downloads a file that isn't on the phone yet.

**Files iCloud has offloaded (settled, one test).** By default the system
downloads an offloaded ("dataless") file when a process reads it. A process
would have to opt out to stop that (`IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`,
[setiopolicy_np](https://keith.github.io/xcode-man-pages/setiopolicy_np.3.html);
[TN3150](https://developer.apple.com/forums/thread/729607)), and Bookworm
doesn't opt out. The read waits for the download and can fail with
`ETIMEDOUT`, so read originals and chunks off the main thread and show the
error. **Test:** with Optimize Mac Storage on, run "Remove Download" on a
document folder in Finder, then open it in Bookworm.

**AAC timing (test).** AAC adds 2112 samples of encoder delay by default, 88 ms
at 24 kHz. Core Audio writes that delay into `.m4a` and trims it when reading
([TN2258](https://developer.apple.com/library/mac/technotes/tn2258/_index.html)),
but no doc says that `AVAudioFile` writing does it. Even at worst the error is a
constant 88 ms, under one word. **Test:** encode one chunk, read it back, and
check that the frame count equals the samples written and the first speech
sample is where the manifest says. If not, store the measured offset in the
manifest.

**Sharing the engine (settled: one process, Swift-side priority).** The engine
handles `speak` requests one at a time, in order (`engine.py:92`). The narrator
keeps at most one request in flight and up to four sentences ready
(`Narrator.swift:308–325`). If the render also keeps one request in flight,
steady playback is fine, but starting or jumping waits for up to one extra
sentence. Avoid that with a two-level queue in `SpeechEngine`: playback
requests go before render requests, and only one request of each is ever sent.
A second engine process would load the voice model twice, for nothing.

**Mac playback from chunks (decided: no).** The Mac needs raw PCM per sentence
to apply the live rate and pauses, and decoding AAC chunks back would cost
quality and code. Instead, build `ideas.md` idea 2 (a PCM clip cache on disk)
first. Then Prepare for Phone encodes from that cache, and the Mac plays from
it, so one render feeds both.

## Open questions

- [ ] Run the four device tests above: bookmark relaunch, offloaded read, AAC
      frame count, and 2× pauses by ear.
