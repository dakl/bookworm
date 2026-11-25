# CLAUDE.md

Glowworm reads text and PDFs aloud: a SwiftUI app (`app/`) and a Python engine
(`engine/`) that it runs as a child process.

## Checks

- `make lint` and `make test` are what CI runs. `make format` applies the
  formatters. New code passes all three, with no warnings.
- The engine tests that need the voice models are skipped in CI. Run them after
  a change to speech: `cd engine && uv run test_pocket.py` (also `test_kokoro.py`
  and `test_engine.py`).
- `make metrics` counts complexity, length, duplication and unused code. On a
  PR, CI keeps one comment starting `<!-- glowworm-metrics -->` with the table
  against the base and the functions the PR made worse. Read it with
  `gh pr view <n> --json comments`, and explain in the PR any number that got
  worse. The numbers are sensors, not targets: never restructure code to move one.
