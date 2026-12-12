---
name: writing-readmes
description: Use when an explicit request asks to create, rewrite, shorten, restructure, or audit a README, project landing page, or onboarding document, including one that has become a reference manual that buries the first five minutes. Encodes the user-first landing order, length budgets, fact-preserving cut-and-relocate procedure, and source rules. Do not load it for an unrelated task that merely touches a README.
license: Apache-2.0
metadata:
  author: devcontainer-base
  version: "1.0.0"
  adapted-from: adewale/good-readme, luongnv89/skills
---

# Writing READMEs

**REQUIRED BACKGROUND:** the `technical-writing` skill (hard rules, truth
rules, style) and a `reviewing-technical-prose` pass before delivery.

## Overview

A README is a landing page; the manual lives in `docs/`. Core principle: **a
newcomer decides in 30 seconds whether this project is for them, so the first
screen answers what this is, why it matters, and how to use it; reference
detail is linked.** The measure of a README is the time from first open to a
working result.

## When to invoke, and not

Invoke only on an explicit request to create, rewrite, shorten, restructure, or
audit a README, project landing page, or onboarding document. Do not restyle a
README during an unrelated task, and do not add one where the request did not
name it.

## The 30-second test

A reader who opens the repository cold must be able to answer, before
scrolling past the first screen:

- What is this?
- Why it matters?
- How do I use it?

If the answer to any one needs a section below the fold, the landing order is
wrong.

## Landing order

1. Title and a one-sentence pitch of 25 words or fewer.
2. Install or open. One command or link, with prerequisites named once.
3. Quick start. The shortest command that produces a visible result, followed
   by the expected result.
4. Optional next links: documentation, examples, support.

No diagram, feature table, table of contents, screenshot, or rationale section
precedes the quick start and its expected output. Badges may sit beside the
title; they do not open a section.

## Modes

- **Create:** no README exists. Build the landing page from the sources.
- **Rewrite:** a README exists. This is the default. Keep every fact,
  restructure the landing, and relocate detail that belongs in `docs/`.
- **Landing-only:** rewrite only the top and leave every later section
  byte-identical. Name the untouched sections in the hand-off.

State the chosen mode in one line before drafting.

## Budgets

- At most 30 non-blank lines before the first `##` section that is not part of
  the landing. Badges and navigation markup do not count.
- The quick start begins before line 100.
- The house split rule applies: past roughly 800 lines of prose, split the
  document and link its parts (`technical-writing`). A brief that sets a line
  cap overrides this rule; name the cap in the hand-off.
- Link, do not duplicate. Reference detail belongs in `docs/`; the README keeps
  a summary and the link.

## Fact preservation

- Every fact, number, name, date, command, flag, default, path, and link is
  kept, moved to a named document, or deleted with a one-line reason.
- A missing fact becomes `[source wanted: <what and from whom>]`; never invent
  or infer one.
- Read the previous version with `git show <base>:README.md`, where `<base>` is
  the ref the brief names; when the brief names none, return the blocker
  instead of guessing. Do not create a backup file and do not write with the
  shell; Git already holds the previous version.
- An added fact is an error like a dropped one.

## Cut and relocate

When the README carries reference material:

1. Enumerate every `##` section and every table row in the current README.
2. Route each one to `README.md` or a named `docs/` file, and record the route
   in the hand-off.
3. Move the text without rewriting its claims. A move is not a license to
   restyle.
4. Retarget every anchor and link that pointed at a moved section, in the
   README and in the destination file.
5. Leave a summary and a link where the section left. Never delete a section
   silently.

Prefer one destination per topic, named plainly: `docs/configuration.md`,
`docs/testing.md`, `docs/troubleshooting.md`.

## Source rules

- Trace every command, flag, path, default, and output to `path:line` or a test
  path. Command output supplied in the brief is marked unverified.
- Do not run project code, install anything, or fetch a link. The README
  describes behavior the sources show.
- Preserve external URLs as given, and mark any link you could not verify.
- Keep one fact in one home; every other page links to it.

## Self-check

Before delivery:

- [ ] A reader can answer what, why, and how from the first screen.
- [ ] The pitch is 25 words or fewer and the landing stays within 30 non-blank
      lines.
- [ ] The quick start has a command and an expected result, before line 100.
- [ ] Every fact in the previous README is present, moved, or deleted with a
      reason.
- [ ] No diagram, feature table, or table of contents precedes the quick start
      output.
- [ ] Every moved anchor and link resolves in its new home.
- [ ] The document passes `reviewing-technical-prose`.

## Hand-off

Report the mode, the files you wrote, and the `docs/` files that must be
created or updated. List every moved section and its destination, and every
deletion with its reason. List every `[source wanted: <what and from whom>]`
gap. For a landing-only change, list the untouched sections so the scope is
visible.
