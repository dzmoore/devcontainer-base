# Local writing-readmes skill

This skill is repository-owned. The skill body adapts patterns only; no upstream
text was copied into the body, which is written in house style for this
repository.

## Sources

- [adewale/good-readme](https://github.com/adewale/good-readme): the 30-second
  test and the failure mode of a README that duplicates `/docs`. MIT license.
  Accessed 2026-12-11.
- [luongnv89/skills](https://github.com/luongnv89/skills), `readme-generator`:
  the landing order, the 25-word pitch cap, the 30-non-blank-line budget,
  "nothing before the quick start output", and fact-preserving rewrite mode.
  MIT license. Accessed 2026-12-11.

Commit pins were not captured; repository `pushed_at` at access was 2026-11-05
for adewale/good-readme and 2026-12-09 for luongnv89/skills.

## Local changes

- The upstream shell sync, backup, and self-editing loops are not adopted.
  `copy-writer` cannot run a write shell; the previous README is read with
  `git show <base>:README.md`.
- The upstream `git fetch` and `pull --rebase` step is not adopted; the skill
  reads local files and git history only.
- The upstream 500-line rule is replaced by the house `technical-writing`
  split rule of roughly 800 lines of prose, and by an explicit
  cut-and-relocate procedure for moving reference detail into `docs/`.
- No `NOTICE` entry is added because no third-party text is reproduced in the
  skill body; the provenance quote is attributed.
