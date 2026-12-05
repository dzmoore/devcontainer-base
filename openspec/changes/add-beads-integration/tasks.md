# Tasks

## 1. Helper skeleton and CLI prerequisite

- [ ] 1.1 Create `.devcontainer/bin/beads` with `--help`, exit codes 1, 2, 3, and 4, and a `bd version` check that requires 1.3.4 or newer and prints the required version when the CLI is missing or older, without installing anything; verify `bash -n .devcontainer/bin/beads` and the missing-CLI message.
- [ ] 1.2 Create `test/beads-smoke.sh` with a fake `bd` on `PATH` that reports a configurable version, and `version-gate` and `helper` cases; isolate `HOME`, `XDG_CONFIG_HOME`, and `XDG_DATA_HOME` with `umask 077`, and assert the suite fails before 1.1 and passes after; verify `bash test/beads-smoke.sh version-gate helper`.

## 2. Store resolution

- [ ] 2.1 Resolve the drafting store through `drafting path`, require `.openspec-store/store.yaml`, and run every command with the store root as the working directory; accept no path option and hardcode no name; verify `bash test/beads-smoke.sh store-resolve` with a healthy store, a store without metadata, and no store.

## 3. Initialization

- [ ] 3.1 Implement `beads init [--prefix <prefix>]`: capture `core.hooksPath` and `git status .githooks`, run `bd init --skip-agents --skip-hooks --prefix <prefix>` then `bd metrics off` in the store, verify the three tracked `.beads` files and the ignored database, compare the hook capture, and print the store root; verify `bash test/beads-smoke.sh init`.
- [ ] 3.2 Add the init failure cases: a changed `core.hooksPath` or `.githooks` state exits 1, an unignored Dolt database exits 1, and a path that is not a store exits 1 with no `bd` call; verify `bash test/beads-smoke.sh init-failures`.

## 4. Read-only commands

- [ ] 4.1 Implement `beads status` as `bd list` in the store root, printing output unchanged; verify `bash test/beads-smoke.sh status`.
- [ ] 4.2 Implement `beads ready` as `bd ready` in the store root, printing output unchanged and creating no `.beads` directory; verify `bash test/beads-smoke.sh ready`.

## 5. Sync

- [ ] 5.1 Implement `beads sync`: confirm the current directory is the resolved store and the origin is credential-free, then run `bd dolt push` in the store root and never in the base; verify `bash test/beads-smoke.sh sync`.
- [ ] 5.2 Add the sync refusals: a credential-bearing origin exits 3, a working directory outside the resolved store exits 2, and neither pushes; verify `bash test/beads-smoke.sh sync-refusals`.

## 6. Bootstrap

- [ ] 6.1 Implement `beads bootstrap` as `bd bootstrap` in a cloned store that carries `.openspec-store/store.yaml`, reporting the restored ledger and refusing any other path; verify `bash test/beads-smoke.sh bootstrap`.

## 7. Doctor

- [ ] 7.1 Implement `beads doctor` with `OK`, `WARN`, and `FAIL` lines over the CLI version, `openspec store doctor`, the tracked `.beads` files, the ignored database, `core.hooksPath`, and the store ID and path, failing on `FAIL` and on a warning under `--strict`; verify `bash test/beads-smoke.sh doctor`.

## 8. Safe inputs

- [ ] 8.1 Validate the prefix against a safe pattern, reject a leading `-` and shell metacharacters before any `bd` call, quote every path and argument, redact userinfo and token shapes, and never use `eval`; verify `bash test/beads-smoke.sh safe-inputs` with a prefix containing a space and a semicolon, a leading dash, and a store path with a space.

## 9. Documentation and privacy

- [ ] 9.1 Document the helper, the six commands, the store-root data placement, the `bd` version requirement, and the safety rules in `README.md` and `.opencode/AGENTS.md`; add a static privacy scan for `.beads` data, a synthetic private name, token shapes, credential-bearing URLs, and key headers; verify `bash test/docs-smoke.sh`, `bash test/agents-smoke.sh`, and `bash test/beads-smoke.sh static-privacy`.

## 10. Integration gate

- [ ] 10.1 Run `bash test/devcontainer-smoke.sh static`, `bash test/agents-smoke.sh`, `bash test/docs-smoke.sh`, `bash test/openspec-smoke.sh`, and `bash test/beads-smoke.sh`, then `openspec validate add-beads-integration --strict`; record the output in the task report.

## Workflow follow-up

- Archive the change after the implementation, validator, and security gates pass.
- Sync the living `beads-integration` spec into `openspec/specs/`.
- Confirm no `.beads` data exists in the base and the drafting store keeps its own.
