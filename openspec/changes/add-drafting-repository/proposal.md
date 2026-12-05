# Proposal

## Why

`devcontainer-base` has no first-class way to keep docs, specs, changes, issues, and a task ledger in a separate private repository. Users either mix private material into the public base or hand-configure paths, and a new agent session has no reliable way to discover where that material lives. The Beads pilot needs one resolved root for its ledger and evidence; the capability that resolves it should exist independently of Beads.

## What Changes

- Add an executable `drafting` helper with `init`, `use-local`, `status`, `path`, `ensure`, and `check`.
- Add an untracked `.devcontainer/drafting.json` configuration, a tracked example file, a `DRAFTING_REPO` environment override, and CLI precedence: CLI > environment > config > `.drafting/` fallback.
- Resolve a remote drafting repository by `<owner>/<name>` through the existing `repo` clone helper; require a private visibility check and refuse public or unknown visibility.
- Treat the drafting repository as an OpenSpec store: it carries an `openspec/` root and a committed `.openspec-store/store.yaml`, and the helper registers or verifies the store and reports its ID.
- Keep `devcontainer-base` store-optional: its own `openspec/` keeps the control-plane specs, and drafting changes are routed with `openspec ... --store <id>`.
- Allow an explicit local drafting path only with `--local`, labelled `local-only`; never call a local path private.
- Create the `.drafting/` fallback as a local OpenSpec store at `$project_root/.drafting`, only after `git -C "$project_root" check-ignore -q .drafting` passes, through `openspec store setup <id> --path "$project_root/.drafting" --no-init-git`; register it on this machine, mode 700, and warn as local-only, unbacked, and unsynced.
- Expose `drafting path --store`, `--specs`, `--changes`, `--docs`, `--issues`, and `--ledger`.
- Pin OpenSpec 2.1.1 for stores; fail closed on a missing or older CLI, an unhealthy store, a duplicate ID, or invalid metadata.
- Document the capability in `README.md` and `.opencode/AGENTS.md`, and add focused tests plus static privacy assertions.
- Add a narrow `repo visibility <slug>` primitive that reuses the existing GitHub App auth and never prints a token.

No existing `repo` command changes behavior. The Beads pilot is the first consumer and remains outside this change.

## Capabilities

### New Capabilities
- `drafting-repository`: configuration layering, validation, remote/local/fallback resolution, privacy refusal, OpenSpec store registration and routing, layout, CLI contract, and safety rules for a user-owned drafting store.

### Modified Capabilities
- `control-plane-workflow`: consumers resolve the drafting root and store ID through `drafting path`, route drafting changes with `--store`, never hardcode a private repository, and surface the fallback warning.
- `spec-artifacts`: a drafting repository is an OpenSpec store with committed metadata and a machine-local registration; the base remains store-optional and routes drafting changes with `--store`.

## Impact

- New executable `.devcontainer/bin/drafting`; additive `repo visibility` in `.devcontainer/bin/repo`.
- `.devcontainer/host-init.sh`, `.devcontainer/post-create.sh`, `.gitignore`, `README.md`, and `.opencode/AGENTS.md`.
- New `test/drafting-smoke.sh` and assertions in the existing smoke suites.
- The OpenSpec CLI at 2.1.1 is the prerequisite, and stores are beta in that release; it is already installed in the base, so the helper adds no runtime dependency of its own.
- The machine store registry stays outside the repository; only `.openspec-store/store.yaml` is committed in the drafting store.
- No private repository name, token, or credential-bearing URL appears in a public file.
- Users who never configure a drafting repository keep the current behavior; their only new option is the local `.drafting/` store.
