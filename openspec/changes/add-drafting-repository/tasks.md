# Tasks

## 1. Helper skeleton and fallback

- [ ] 1.1 Create `.devcontainer/bin/drafting` with `--help`, project-root resolution, the `.drafting/` fallback path, a local-only warning, and exit codes 2 and 4; verify `bash -n .devcontainer/bin/drafting`.
- [ ] 1.2 Create `test/drafting-smoke.sh` with `helper` and `fallback-path` cases; isolate `HOME`, `XDG_CONFIG_HOME`, and `XDG_DATA_HOME` under `/tmp/opencode` with `umask 077`, disable telemetry in the isolated config, create a local bare remote fixture, and assert the suite fails before 1.1 and succeeds after; verify `bash test/drafting-smoke.sh helper fallback-path`.
- [ ] 1.3 Make `host-init.sh` create `.drafting` mode 700 with `umask 077`, add `.drafting/`, `.devcontainer/drafting.json`, and `.devcontainer/.drafting.lock` to `git rev-parse --git-path info/exclude` idempotently, and add the same patterns to `.gitignore`; leave `.drafting` as an empty local store root for task 5.2 to materialize; verify `bash test/drafting-smoke.sh fallback-ignore` and `bash -n .devcontainer/host-init.sh`; run the ignore check from a subdirectory.

## 2. OpenSpec store capability and registry

- [ ] 2.1 Add a startup capability check to `drafting`: require `openspec` 2.1.1 or newer and the `openspec store list --json` and `openspec store doctor --json` commands; fail closed with a clear message and exit 1 when the CLI is missing, older, or lacks store commands; do not reimplement the registry. Verify `bash test/drafting-smoke.sh store-capability`, including a fake 2.1.0 `openspec` on `PATH`.
- [ ] 2.2 Add store metadata and registration helpers: read `.openspec-store/store.yaml`, `openspec store list --json`, and `openspec store doctor <id> --json`; expose store-ID extraction, registered and healthy checks, duplicate-ID detection, and stale-registry detection; validate every store ID against `^[A-Za-z0-9][A-Za-z0-9._-]*$`, reject a leading `-`, whitespace, or a semicolon before any CLI call, and never parse or write the machine registry directly. Verify `bash test/drafting-smoke.sh store-registry` with isolated `HOME`, `XDG_CONFIG_HOME`, and `XDG_DATA_HOME` and a local store created by `openspec store setup <id> --path <path> --no-init-git --json` plus `openspec store register <path> --id <id> --yes --json`; include store IDs with spaces, a semicolon, and a leading dash, plus a path with spaces; assert exit 2 and no `openspec` invocation for the unsafe IDs, and assert the path reaches the CLI as one quoted argument.
- [ ] 2.3 Add `store-routing` coverage: create a temporary local store with `openspec store setup <id> --path <path> --no-init-git --json`, register it, create a change with `openspec new change <name> --store <id>`, then run `openspec status --change <name> --store <id>`, `openspec validate <name> --store <id>`, and `openspec archive <name> --store <id> -y`; assert the base `openspec/config.yaml` has no `store:` line and base `openspec/` remains the control-plane root; treat `references:` as optional and read-only; assert every routed command passes the store as one `--store="$id"` argument and that no `eval` appears in the helper. Verify `bash test/drafting-smoke.sh store-routing` and `! grep -q '^store:' openspec/config.yaml`.

## 3. Repository visibility

- [ ] 3.1 Add `repo visibility <owner>/<name>` to `.devcontainer/bin/repo`, reusing `select_auth` and the GitHub API; print `private`, `public`, or `unknown`, exit 3 for public or unknown, exit 2 for an invalid slug, and never print a token; assert no token, auth header, or credential-bearing URL on stdout or stderr on success and failure, assert no `set -x`, and verify a mismatched host sends no token; verify `bash test/drafting-smoke.sh repo-visibility` and the existing `repo clone` smoke path.

## 4. Configuration and precedence

- [ ] 4.1 Add `.devcontainer/drafting.example.json` with version, mode, repo, path, store, openspec_root, layout (`docs`, `specs`, `changes`, `issues`, `ledger`), visibility, and verified-at keys and placeholder values only; `layout.specs` defaults to `openspec/specs` and `layout.changes` defaults to `openspec/changes`; verify `bash test/drafting-smoke.sh example-config` and a scan for a real owner, repository, or token.
- [ ] 4.2 Implement strict config parsing, `DRAFTING_CONFIG`, `DRAFTING_REPO` as a remote slug only, and precedence CLI > environment > config > fallback; add `store` and `openspec_root`; validate the layout defaults for `specs` and `changes`; malformed JSON, unknown keys, an invalid mode, a local path in `DRAFTING_REPO`, and `--repo` plus `--local` exit 2 and never fall through; refuse a tracked or unignored `DRAFTING_CONFIG`; verify `bash test/drafting-smoke.sh precedence invalid-config store-config`.

## 5. Local mode and fallback store

- [ ] 5.1 Implement `drafting init --local <absolute-path>` and `drafting use-local`: validate an existing non-symlink directory; if it is a healthy OpenSpec root, register it with `openspec store register <path> --id <id> --yes --json`; if it is not, require explicit `--init-store` before `openspec init --tools none <path>` plus registration; label the mode `local-only`, write mode-600 config with the store ID and `openspec_root`, and refuse a local path without `--local`; verify `bash test/drafting-smoke.sh local-mode local-register`.
- [ ] 5.2 Implement the implicit `.drafting` fallback as a local OpenSpec store: derive a stable project-scoped store ID; run `git -C "$project_root" check-ignore -q .drafting` before any setup or write and refuse when it fails; create the store with `umask 077`, mode 700, and `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git --json`; register it; label it local-only, unbacked, and unsynced; leave existing data intact; verify `bash test/drafting-smoke.sh local-fallback` with a subdirectory run that asserts `<project>/.drafting` exists, `subdir/.drafting` does not, the directory is mode 700, and no store setup ran before a failed ignore check.

## 6. Read-only path and status

- [ ] 6.1 Implement `drafting path` and `--docs`, `--specs`, `--changes`, `--issues`, `--ledger`, and `--store`; print one absolute path or the store ID on stdout, send warnings to stderr, never clone or create a directory, and exit 4 for a missing root and 2 for multiple flags; verify `bash test/drafting-smoke.sh path-readonly store-path`.
- [ ] 6.2 Implement `drafting status` and `status --json` with source, mode, root, label, visibility, layout, warnings, fallback state, store ID, registration state, and doctor state; public or unknown visibility exits 3; a remote config leaves existing `.drafting` data in place and reports the fallback inactive; verify `bash test/drafting-smoke.sh status store-status`.

## 7. Check and privacy refusal

- [ ] 7.1 Implement `drafting check` and `--strict` with `OK`, `WARN`, and `FAIL` lines; missing optional layout roots are warnings, unregistered or unhealthy stores fail, public or unknown visibility exits 3, and `--strict` turns a warning into exit 1; verify `bash test/drafting-smoke.sh check store-check`.

## 8. Remote initialization and layout

- [ ] 8.1 Implement `drafting init --repo <owner>/<name>`: verify visibility before cloning, clone through `repo clone`, verify a credential-free origin, then verify and register an existing store; if the clone has no OpenSpec root, require explicit `--init-store` before `openspec init --tools none <path>` plus `openspec store register <path> --id <id> --yes --json`, never silently create a root, and write the store ID and `openspec_root` into mode-600 config atomically; print the root on stdout and leave no config on refusal or clone failure; verify `bash test/drafting-smoke.sh init-remote init-store`.
- [ ] 8.2 Implement `drafting ensure` for remote, local, and fallback roots; create the default `docs`, `openspec/specs`, `openspec/changes`, `issues`, and `ledger` directories, honor layout overrides, make a second run idempotent, repair and re-register or re-doctor the store, and refuse an unignored fallback; run `umask 077`, apply `chmod 700` to a fallback it creates or repairs, and assert mode 700 whether or not `host-init.sh` ran; verify `bash test/drafting-smoke.sh ensure-layout ensure-store`.

## 9. Safety, store failures, and concurrency

- [ ] 9.1 Reject credential-bearing origins, symlinked roots, a symlinked layout subpath, and layout values that contain `..` or escape the root; redact userinfo and token-shaped strings from all output; print only the host for a credential-bearing origin; verify `bash test/drafting-smoke.sh redaction credential-origin`.
- [ ] 9.2 Map store failure modes to clear messages and nonzero exits without falling through: non-empty non-OpenSpec folder, missing store, unhealthy doctor, duplicate ID, version mismatch, unregistered clone, stale registry entry, and no Git remote for a remote store; verify `bash test/drafting-smoke.sh store-failures`.
- [ ] 9.3 Record `verified_at`; warn from `path` when it is older than seven days; make `check --verify` force a fresh visibility and store-doctor check; verify `bash test/drafting-smoke.sh stale-stamp`.
- [ ] 9.4 Wrap `init`, `ensure`, and `use-local` in an `flock` on `.devcontainer/.drafting.lock` and write config through a same-directory temp file plus atomic rename; verify `bash test/drafting-smoke.sh parallel-init` and the static writer contract.
- [ ] 9.5 Detect a detached drafting clone in `status` and `check`, warn without crashing, and fail only under `check --strict`; verify `bash test/drafting-smoke.sh detached`.

## 10. Installation and documentation

- [ ] 10.1 Symlink `.devcontainer/bin/drafting` into `$HOME/.local/bin` from `post-create.sh` and repair an existing fallback directory to mode 700 without following a symlink; do not create or copy the machine store registry; verify `bash test/devcontainer-smoke.sh static` and the runtime `command -v drafting` check.
- [ ] 10.2 Document store-optional routing, `--store <id>` commands, store ID resolution, registration, `store setup`/`register`/`doctor`, the local store fallback, the base's missing `store:` line, optional read-only `references:`, and the Beads boundary in `README.md` and `.opencode/AGENTS.md`; never hardcode a private repository or path and surface the fallback warning; verify `bash test/docs-smoke.sh` and `bash test/agents-smoke.sh`.

## 11. Integration and static privacy

- [ ] 11.1 Update `test/openspec-smoke.sh` to assert `proposal.md`, `design.md`, `tasks.md`, and the three delta specs for `add-drafting-repository`, and assert the base `openspec/config.yaml` has no `store:` line; verify `bash test/openspec-smoke.sh` and `openspec validate add-drafting-repository --strict`.
- [ ] 11.2 Add a static privacy scan over `git ls-files`; include a fixture that makes the scan fail before the check exists; scan for the synthetic fixture name, token shapes, credential-bearing URLs, private-key headers (`BEGIN ... PRIVATE KEY`), cloud key IDs (`AKIA`), and the repository's existing secret-scanner patterns; take the real name only from an untracked mode-600 file or environment variable, never from a tracked file; add a self-check that the test source contains no real name; assert the sentinel real name is absent from stdout and stderr and is not echoed into the task report; verify `bash test/drafting-smoke.sh static-privacy`.
- [ ] 11.3 Run the integration gate: `bash test/devcontainer-smoke.sh static`, `bash test/agents-smoke.sh`, `bash test/docs-smoke.sh`, `bash test/openspec-smoke.sh`, `bash test/drafting-smoke.sh store-routing store-failures`, and `openspec validate add-drafting-repository --strict`; record the output in the task report.

## Workflow follow-up

- Archive the change after the implementation, validator, and security gates pass.
- Sync the living `drafting-repository` spec into `openspec/specs/`.
- Confirm the base remains store-optional: no `store:` line in `openspec/config.yaml` and no machine registry committed.
