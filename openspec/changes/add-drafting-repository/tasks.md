# Tasks

## 1. Helper skeleton and fallback

- [ ] 1.1 Create `.devcontainer/bin/drafting` with `--help`, project-root resolution, the `.drafting/` fallback path, a local-only warning, and exit codes 2 and 4; verify `bash -n .devcontainer/bin/drafting` is clean.
- [ ] 1.2 Add the `helper` and `fallback-path` cases to a new `test/drafting-smoke.sh`; verify the suite fails before 1.1 and passes after, including the absent-fallback exit 4.
- [ ] 1.3 Make `host-init.sh` create `.drafting` mode 700 with `umask 077`, add `.drafting/`, `.devcontainer/drafting.json`, and `.devcontainer/.drafting.lock` to `git rev-parse --git-path info/exclude` idempotently, and add the same patterns to `.gitignore`; verify `bash test/drafting-smoke.sh fallback-ignore` and `bash -n .devcontainer/host-init.sh`; run the ignore check from a subdirectory.

## 2. Repository visibility

- [ ] 2.1 Add `repo visibility <owner>/<name>` to `.devcontainer/bin/repo`, reusing `select_auth` and the GitHub API; print `private`, `public`, or `unknown`, exit 3 for public or unknown, exit 2 for an invalid slug, and never print a token; assert stdout and stderr contain no token on success and failure, assert no `set -x`, and verify a mismatched host sends no token; verify `bash test/drafting-smoke.sh repo-visibility` and the existing `repo clone` smoke path.

## 3. Configuration and precedence

- [ ] 3.1 Add `.devcontainer/drafting.example.json` with the version, mode, repo, path, layout, visibility, and verified-at keys and placeholder values only; verify `bash test/drafting-smoke.sh example-config` and a scan for a real owner, repository, or token.
- [ ] 3.2 Implement strict config parsing, `DRAFTING_CONFIG`, `DRAFTING_REPO` as a remote slug only, and precedence CLI > environment > config > fallback; malformed JSON, unknown keys, an invalid mode, a local path in `DRAFTING_REPO`, and `--repo` plus `--local` exit 2 and never fall through; refuse a tracked or unignored `DRAFTING_CONFIG`; verify `bash test/drafting-smoke.sh precedence invalid-config`.

## 4. Local mode and switching

- [ ] 4.1 Implement `drafting init --local <absolute-path>` and `drafting use-local`, validate an existing non-symlink directory, label the mode `local-only`, write mode-600 config, and refuse a local path without `--local`; verify `bash test/drafting-smoke.sh local-mode`.

## 5. Read-only path and status

- [ ] 5.1 Implement `drafting path` and `--docs`, `--specs`, `--issues`, and `--ledger`; print one absolute path on stdout, send warnings to stderr, never clone or create a directory, and exit 4 for a missing root and 2 for multiple subpath flags; verify `bash test/drafting-smoke.sh path-readonly`.
- [ ] 5.2 Implement `drafting status` and `status --json` with source, mode, root, label, visibility, layout, warnings, and fallback state; public or unknown visibility exits 3; a remote config leaves existing `.drafting` data in place and reports the fallback inactive; verify `bash test/drafting-smoke.sh status`.

## 6. Check and privacy refusal

- [ ] 6.1 Implement `drafting check` and `--strict` with `OK`, `WARN`, and `FAIL` lines; missing optional layout roots are warnings, public or unknown visibility exits 3, and `--strict` turns a warning into exit 1; verify `bash test/drafting-smoke.sh check`.

## 7. Remote initialization and layout

- [ ] 7.1 Implement `drafting init --repo <owner>/<name>`: verify visibility before cloning, clone through `repo clone`, verify a credential-free origin, write mode-600 config atomically, print the root on stdout, and leave no config on a refusal or clone failure; verify `bash test/drafting-smoke.sh init-remote`.
- [ ] 7.2 Implement `drafting ensure` for the remote, local, and fallback roots; create the default `docs`, `specs`, `issues`, and `ledger` directories, honor layout overrides, make a second run idempotent, and refuse an unignored fallback; verify `bash test/drafting-smoke.sh ensure-layout`.

## 8. Safety, redaction, and concurrency

- [ ] 8.1 Reject credential-bearing origins, symlinked roots, a symlinked layout subpath, and layout values that contain `..` or escape the root; redact userinfo and token-shaped strings from all output; print only the host for a credential-bearing origin; verify `bash test/drafting-smoke.sh redaction credential-origin`.
- [ ] 8.2 Record `verified_at`, warn from `path` when it is older than seven days, and make `check --verify` force a fresh visibility check; verify `bash test/drafting-smoke.sh stale-stamp`.
- [ ] 8.3 Wrap `init`, `ensure`, and `use-local` in an `flock` on `.devcontainer/.drafting.lock` and write config through a same-directory temp file plus atomic rename; verify `bash test/drafting-smoke.sh parallel-init` and the static writer contract.
- [ ] 8.4 Detect a detached drafting clone in `status` and `check`, warn without crashing, and fail only under `check --strict`; verify `bash test/drafting-smoke.sh detached`.

## 9. Installation and documentation

- [ ] 9.1 Symlink `.devcontainer/bin/drafting` into `$HOME/.local/bin` from `post-create.sh` and repair an existing fallback directory to mode 700 without following a symlink; verify `bash test/devcontainer-smoke.sh static` and the runtime `command -v drafting` check.
- [ ] 9.2 Document the helper, subcommands, modes, precedence, exit codes, `repo visibility`, fallback warning, layout, and Beads boundary in `README.md`; tell consumers in `.opencode/AGENTS.md` to resolve with `drafting path`, never hardcode a private repository, and surface the fallback warning; verify `bash test/docs-smoke.sh` and `bash test/agents-smoke.sh`.

## 10. Integration and static privacy

- [ ] 10.1 Update `test/openspec-smoke.sh` to assert `proposal.md`, `design.md`, `tasks.md`, and the three delta specs for `add-drafting-repository`; verify `bash test/openspec-smoke.sh` and `openspec validate add-drafting-repository --strict`.
- [ ] 10.2 Add a static privacy scan over `git ls-files`; include a fixture that makes the scan fail before the check exists; scan for the synthetic fixture name, token shapes, and credential-bearing URLs; take the real name only from an untracked mode-600 file or environment variable, never from a tracked file; add a self-check that the test source contains no real name; verify `bash test/drafting-smoke.sh static-privacy`.
- [ ] 10.3 Run the integration gate: `bash test/devcontainer-smoke.sh static`, `bash test/agents-smoke.sh`, `bash test/docs-smoke.sh`, `bash test/openspec-smoke.sh`, and `openspec validate add-drafting-repository --strict`; record the output in the task report.

## Workflow follow-up

- Archive the change after the implementation, validator, and security gates pass.
- Sync the living `drafting-repository` spec into `openspec/specs/`.
