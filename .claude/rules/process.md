---
paths:
  - "SDLC.md"
  - "CODE_REVIEW.md"
  - ".ai/agentic.config.json"
  - ".ai/trackers/**"
  - "skills-lock.json"
---

# Process, labels, QA, merging

Read first: `SDLC.md` ("Linear ticket format", "Linear keys and the installed skills"), `.ai/agentic.config.json`, `.ai/trackers/linear.md` (issues, Linear team `LIN`) and `.ai/trackers/github.md` (PRs, CI, PR labels), `CODE_REVIEW.md`.

## Labels, review nits and the QA comment

Labels per `SDLC.md` "Labels" (upstream pipeline labels plus the repository's own): issues (in Linear) get one `type:*` (`bug`/`feature`/`chore`), one `area:*` (`dictation`/`meetings`/`notes`/`app`/`web`), a status (`Backlog`, `Needs decision`, `Todo`) instead of a `state:*` label and a place in a Linear project and cycle (no GitHub milestone, `beta.2` and `later` are dropped) instead of a priority label, and `owner-action` when it waits for the owner's work; PRs get the pipeline label, `type:*`, `area:*`, one `risk-*` and the QA label of their lane. No label-rationale prose. Review nits are fixed in the same PR or dropped, never filed; only real bugs become issues, and flaky tests go to the "Flaky tests" umbrella issue (GitHub #240 until it is migrated to Linear). One QA comment per PR, edited in place, with the `QA head:` line.
