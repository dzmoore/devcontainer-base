# Design

## Context

`devcontainer-base` resolves a drafting repository as an OpenSpec store through the `add-drafting-repository` change: `drafting path` returns the store root, the store carries `openspec/` and a committed `.openspec-store/store.yaml`, and the base itself stays store-optional. That change stops at the store.

Beads is a dependency-aware issue database for coding agents, shipped as the `bd` CLI with its state in `.beads/` plus a Dolt database. Nothing in the base runs it against the store. A user who wants a task ledger for planning work therefore runs `bd` by hand in a directory they pick, which invites two failures: the ledger lands in the public base, or the working directory is wrong and the command edits the wrong repository.

See `proposal.md` for the motivation and scope.

## Goals / Non-Goals

**Goals:**
- Run `bd` against the resolved drafting store through one supported entry point.
- Keep every `.beads` file and the Dolt database out of this public repository.
- Preserve the existing `.githooks` guards across `bd init`.
- Fail closed on a missing CLI, an unhealthy store, or a changed hook configuration.

**Non-Goals:**
- Installing, bundling, or upgrading `bd`. The helper checks the version and stops.
- Any ledger content in `devcontainer-base`, including examples with real issues.
- Reimplementing OpenSpec stores or the `drafting` helper; the helper calls both.
- Replacing the control plane's `.superpowers/sdd/` ledger path or the OpenSpec workflow.

## Decisions

### Decision: A `beads` helper in the base, with the data in the store

A new `.devcontainer/bin/beads` owns store resolution, the `bd` version check, and the six commands. Every `.beads` file and the Dolt database stay inside the resolved store, beside `openspec/`, `docs/`, `issues/`, and `ledger/`.

**Why:** the base is public and the ledger is not. Keeping the helper in the base makes the integration shareable, while keeping the data in the store means a clone of the base never carries another user's queue.

### Decision: Resolve through `drafting path`

The helper asks `drafting path` for the store root, confirms the path holds an OpenSpec store with `.openspec-store/store.yaml`, and runs `bd` with that root as the working directory. It accepts no separate path option.

**Why:** one resolver keeps a single source of truth for the root. A second flag would let a user point `bd` at a directory the rest of the toolchain does not know about, and a hardcoded path would put a private location in a public file.

### Decision: Six commands with narrow writes

`init` writes the ledger; `status`, `ready`, and `doctor` read; `sync` publishes; `bootstrap` restores a clone.

- `beads init [--prefix <prefix>]` runs `bd init --skip-agents --skip-hooks --prefix <prefix>` and `bd metrics off` in the store, verifies the tracked and ignored files, and prints the store root.
- `beads status` runs `bd list`, and `beads ready` runs `bd ready`. Both print the command output unchanged and write nothing.
- `beads sync` runs `bd dolt push` in the store.
- `beads bootstrap` runs `bd bootstrap` in a cloned store.
- `beads doctor` reports the checks listed in the spec with `OK`, `WARN`, and `FAIL` lines.

**Why:** each command maps to one `bd` invocation, so a reader can predict what a command touches from its name. A wrapper that mixed reads and writes would make the read-only guarantee of `status` and `ready` impossible to state.

### Decision: `init` captures the hook state

Before and after `bd init`, the helper records `core.hooksPath` and the `git status` of `.githooks/`, and exits 1 when either changed. It passes `--skip-agents --skip-hooks`, then runs `bd metrics off` in the same session.

**Why:** the base sets `core.hooksPath` to `.githooks`, and the exact behavior of `--skip-hooks` outside `.git/hooks` is unverified. Capturing both sides turns that uncertainty into a checked result: a repository with working guards either keeps them or the command stops. `bd metrics off` immediately after init also covers the single anonymous event that initialization can send before the switch.

### Decision: `bd` is a pinned prerequisite the helper does not install

The helper requires `bd` 1.3.4 or newer, reports the required version when the CLI is missing or older, and exits 1. It does not download, install, or upgrade `bd`.

**Why:** the base already declines to own a package manager for its tools, and a helper that installs software turns a version check into a network dependency. Beads is a 1.x tool whose commands can change, so an explicit floor with a clear message is safer than a silent success on an old binary.

### Decision: `sync` publishes from the store only

Before any push, `beads sync` confirms that the store root is the resolved drafting store and that the store origin carries no credential. It then runs `bd dolt push` in the store and never in the base.

**Why:** the ledger's history travels on a Dolt ref to the store's own remote. A push from the base would publish to a repository that does not hold the ledger, and a credential-bearing origin would put a secret into `.beads/config.yaml`, which is tracked.

### Decision: Queue state in Beads, documents in the store

Beads holds open items, dependencies, priorities, and ready-work queries. Briefs, reports, validation evidence, and diagrams stay as files under the store's `docs/`, `issues/`, and `ledger/` roots, and an issue links them by path.

**Why:** Beads stores text fields and metadata, not attachments. Moving long evidence into issue descriptions would make the ledger slow to read and the evidence hard to review, and the store already has a layout for those files.

### Decision: Inputs are untrusted

Every prefix and path is validated and quoted before it reaches `bd`, a prefix with a leading `-` is rejected, and the helper never uses `eval`. Output is redacted for userinfo and token-shaped strings.

**Why:** a prefix becomes part of the `bd` command line, and a value that starts with `-` becomes a flag. Quoted arguments keep a path with a space from splitting into two arguments, and redaction keeps a misconfigured remote out of a log.

## Risks / Trade-offs

- **A young 1.x CLI** → pin 1.3.4 or newer, fail closed on an older binary, and re-read the Beads documentation before raising the floor.
- **`--skip-hooks` outside `.git/hooks` is unverified** → capture `core.hooksPath` and the `.githooks` state before and after init, and fail on a change.
- **`bd dolt push` may bypass Git hooks** → the helper checks the origin and the resolved store itself, and the pilot records whether the `pre-push` guard fires on a Dolt push.
- **A wrong working directory** → every command resolves the store first and runs there; no command runs `bd` in the base.
- **Ledger data leaking into the base** → `.beads` is never created outside the store, and a static privacy assertion scans public files for ledger content and credential shapes.

## Migration Plan

No behavior changes for a user without a drafting store: the helper exits 4 and writes nothing. To adopt, run `drafting use-local` or configure a drafting store, then run `beads init` once in that store. A fresh clone runs `beads bootstrap`. Rollback is deleting `.beads/` from the store; the helper never deletes it, and the store's other content is untouched.
