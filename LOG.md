# Work log

Chronological record of what was done, by which party, and with access to which materials. Times are US Pacific.

Parties:
- **Owner**: runs the project.
- **Coordinator**: Claude Opus 5.5 in Claude Code. Spec side; delivers spec handoffs and launches implementation agents. Never writes implementation code.
- **Implementation agents**: fresh Claude Opus 5.5 subagents with no prior context. They receive only `spec/`, upstream Chromium and public documentation.

## 2026-10-24

- **~21:30** Repository created. Spec handoff v1: `spec/` copied verbatim from the spec team's repository at commit `048debd` (`arccore-interface.md`, `boot-and-process-model.md`, `open-questions.md`, `runtime-observations.md`); hashes in `spec/HANDOFF.sha256`. Upstream Chromium checked out at tag `156.0.8078.48` (shallow, unmodified) for building.
