# Proposal

## Why

`devcontainer-base` can resolve a drafting repository as an OpenSpec store, which gives planning material one root for docs, specs, changes, and issues. It has no supported way to run Beads (`bd`) against that store: a user either runs `bd` by hand, installs it ad hoc, or risks placing ledger data in the public base. The pilot needs a supported path with the data kept outside this repository.

## What Changes

- Add a `beads` helper at `.devcontainer/bin/beads` with `init`, `status`, `ready`, `sync`, `bootstrap`, and `doctor`.
- Resolve the drafting store through `drafting path`, confirm it is a healthy OpenSpec store, and run `bd` with the store root as the working directory.
- `beads init [--prefix <prefix>]` runs `bd init --skip-agents --skip-hooks --prefix <prefix>` and `bd metrics off` in the store, verifies the tracked `.beads` files and the ignored database, captures `core.hooksPath` and the `.githooks` state before and after, and prints the store root.
- `beads status` runs `bd list`, `beads ready` runs `bd ready`, and `beads bootstrap` runs `bd bootstrap`, each in the store root.
- `beads sync` runs `bd dolt push` to the store origin after a credential-free origin check, and never pushes from the base.
- `beads doctor` checks the CLI version, store health, the tracked `.beads` files, the ignored database, `core.hooksPath`, and the store identity.
- Pin a `bd` 1.x minimum at 1.3.4 and fail closed on a missing or older CLI. The helper does not install or upgrade `bd`.
- Validate prefixes and paths, quote every argument, redact credentials, and never use `eval`.
- Document the capability in `README.md` and `.opencode/AGENTS.md`, and add focused tests plus static privacy assertions.

No existing `repo` or `drafting` command changes behavior. The ledger data lives in the user's drafting store, so the public repository gains no ledger content.

## Capabilities

### New Capabilities
- `beads-integration`: store resolution, the six helper commands, the `bd` version prerequisite, ledger data placement, sync ownership, and safety rules for running Beads against a drafting store.

### Modified Capabilities
- `control-plane-workflow`: consumers run ledger commands through the `beads` helper, never run `bd` in the base, and keep ledger data out of public artifacts.

## Impact

- New executable `.devcontainer/bin/beads`; `README.md` and `.opencode/AGENTS.md` documentation.
- New `test/beads-smoke.sh` and assertions in the existing smoke suites.
- `bd` 1.3.4 or newer is a prerequisite the helper checks and does not install.
- The `add-drafting-repository` change is a dependency: this change consumes `drafting path` and the OpenSpec store model, and adds no delta to that capability.
- No private repository name, token, credential-bearing URL, or ledger data appears in a public file.
- Users who do not configure a drafting store see no change; the helper exits 4 and writes nothing.
