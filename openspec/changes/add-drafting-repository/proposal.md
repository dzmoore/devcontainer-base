# Proposal

## Why

`devcontainer-base` has no first-class way to keep docs, specs, issues, and a task ledger in a separate private repository. Users either mix private material into the public base or hand-configure paths, and a new agent session has no reliable way to discover where that material lives. The Beads pilot needs one resolved root for its ledger and evidence; the capability that resolves it should exist independently of Beads.

## What Changes

- Add an executable `drafting` helper with `init`, `use-local`, `status`, `path`, `ensure`, and `check`.
- Add an untracked `.devcontainer/drafting.json` configuration, a tracked example file, a `DRAFTING_REPO` environment override, and CLI precedence: CLI > environment > config > `.drafting/` fallback.
- Resolve a remote drafting repository by `<owner>/<name>` through the existing `repo` clone helper; require a private visibility check and refuse public or unknown visibility.
- Allow an explicit local drafting path only with `--local`, labelled `local-only`; never call a local path private.
- Add a `.drafting/` fallback under the project root, mode 700, ignored through `git rev-parse --git-path info/exclude` and the tracked `.gitignore`, with a warning that it is local-only, unbacked, and unsynced.
- Expose `drafting path` and conventional `docs`, `specs`, `issues`, and `ledger` subpaths without forcing the drafting repository to adopt an OpenSpec root.
- Document the capability in `README.md` and `.opencode/AGENTS.md`, and add focused tests plus static privacy assertions.
- Add a narrow `repo visibility <slug>` primitive that reuses the existing GitHub App auth and never prints a token.

No existing `repo` command changes behavior. The Beads pilot is the first consumer and remains outside this change.

## Capabilities

### New Capabilities
- `drafting-repository`: configuration layering, validation, remote/local/fallback resolution, privacy refusal, layout, CLI contract, and safety rules for a user-owned drafting repository.

### Modified Capabilities
- `control-plane-workflow`: consumers resolve the drafting root through `drafting path`, never hardcode a private repository, and surface the fallback warning.
- `spec-artifacts`: a drafting repository is not automatically an OpenSpec root; the `specs` root is conventional and configurable, and the OpenSpec root requirement applies to the repository under change.

## Impact

- New executable `.devcontainer/bin/drafting`; additive `repo visibility` in `.devcontainer/bin/repo`.
- `.devcontainer/host-init.sh`, `.devcontainer/post-create.sh`, `.gitignore`, `README.md`, and `.opencode/AGENTS.md`.
- New `test/drafting-smoke.sh` and assertions in the existing smoke suites.
- No new runtime dependency. No private repository name, token, or credential-bearing URL appears in a public file.
- Users who never configure a drafting repository keep the current behavior; their only new option is the local `.drafting/` fallback.
