---
paths:
  - "SDLC.md"
  - "CODE_REVIEW.md"
  - ".ai/agentic.config.json"
  - ".ai/trackers/**"
  - "skills-lock.json"
---

# Process, labels, QA, merging

Read first: `SDLC.md`, `.ai/agentic.config.json`, `.ai/trackers/linear.md` (issues, in Linear) and `.ai/trackers/github.md` (PRs, reviews, CI, PR labels), `CODE_REVIEW.md`.

## Labels, review nits and the QA comment

Labels per `SDLC.md` "Labels" (upstream pipeline labels plus the repository's own): issues get one `type:*` (`bug`/`feature`/`chore`), one `area:*` (`dictation`/`meetings`/`notes`/`app`), at most one `state:*` and a milestone (`beta.2` or `later`, when it is needed); priority is Linear's native field, never a label; PRs get the pipeline label, `type:*`, `area:*`, one `risk-*` and the QA label of their lane. No label-rationale prose. Review nits are fixed in the same PR or dropped, never filed; only real bugs become issues, and flaky tests go to the "Flaky tests" umbrella issue (#240). One QA comment per PR, edited in place, with the `QA head:` line.
