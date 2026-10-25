# arc-alive

Keeps the Arc browser for macOS usable after The Browser Company shuts it down on 2026-12-22, by replacing its Chromium engine framework (`ArcCore.framework`) with an open, clean-room reimplementation built on upstream Chromium.

Not affiliated with or endorsed by The Browser Company. arc-alive ships no Arc code or assets; it works only with a copy of the final Arc release (1.170.0) that you already have.

## Clean-room process

- `spec/` is the only description of ArcCore available to the implementation. It is written by a separate spec team that analyzes Arc; it is handed over as a whole, and each handoff is recorded in `LOG.md` with its source commit and hashes (`spec/HANDOFF.sha256`).
- Everyone writing code in this repo works only from `spec/`, upstream Chromium and public documentation. They never see Arc's or Dia's binaries, disassembly, class-dumps or the spec team's notes.
