# Spec Delta

## Purpose

Runs Beads (`bd`) against the drafting OpenSpec store behind one helper, keeping the ledger and its Dolt database in the user's store and out of the public base, with a pinned CLI version, explicit sync ownership, and fail-closed checks.

## ADDED Requirements

### Requirement: The Beads data lives in the drafting store

The `beads` helper SHALL keep every `.beads` file and the Dolt database inside the resolved drafting store, beside `openspec/`, `docs/`, `issues/`, and `ledger/`. It SHALL NOT create `.beads/` in `devcontainer-base` or any repository other than the resolved store. With no resolved store it SHALL exit 4 and write nothing.

#### Scenario: Store holds the ledger
- **WHEN** `beads init` runs
- **THEN** `.beads/` appears under the store root.

#### Scenario: No ledger in the base
- **WHEN** any `beads` command runs with `devcontainer-base` as the current directory
- **THEN** no `.beads/` appears in the base.

#### Scenario: No store is resolved
- **WHEN** no drafting store resolves
- **THEN** the helper exits 4 and writes nothing.

### Requirement: The helper resolves the store before running bd

Before running `bd`, the helper SHALL resolve the drafting store through `drafting path`, confirm the path contains `.openspec-store/store.yaml`, and use that path as the working directory. It SHALL NOT accept a separate path option, and it SHALL NOT hardcode a repository name or path.

#### Scenario: Store is resolved
- **WHEN** a drafting store exists
- **THEN** `bd` runs with the store root as the working directory.

#### Scenario: Unhealthy store is refused
- **WHEN** the store root lacks `.openspec-store/store.yaml`
- **THEN** the helper exits 1 and runs no `bd` command.

#### Scenario: Path comes from the resolver
- **WHEN** the helper prints a path
- **THEN** it prints the value returned by `drafting path`.

### Requirement: `beads init` initializes the store ledger

`beads init [--prefix <prefix>]` SHALL run `bd init --skip-agents --skip-hooks --prefix <prefix>` and `bd metrics off` in the store root, verify that `.beads/config.yaml`, `.beads/metadata.json`, and `.beads/.gitignore` are tracked while the Dolt database is ignored, and print the store root. It SHALL exit 1 when `core.hooksPath` or the `.githooks` state changed.

#### Scenario: Tracked files and ignored database
- **WHEN** `beads init` completes
- **THEN** the three `.beads` files are tracked and the database directory is ignored.

#### Scenario: Metrics are disabled
- **WHEN** `beads init` completes
- **THEN** `bd metrics off` ran in the same session.

#### Scenario: Hooks are preserved
- **WHEN** `beads init` completes
- **THEN** `core.hooksPath` and `.githooks/` match the values captured before init, and a difference exits 1.

#### Scenario: Prefix is optional
- **WHEN** `--prefix` is absent
- **THEN** the helper runs `bd init` without a prefix flag.

### Requirement: `beads status` and `beads ready` are read-only

`beads status` SHALL run `bd list` in the store root, and `beads ready` SHALL run `bd ready` in the store root; each SHALL print the command output unchanged on stdout and warnings on stderr. Both SHALL be read-only and SHALL NOT create, clone, initialize, or sync anything.

#### Scenario: Status lists the ledger
- **WHEN** `beads status` runs
- **THEN** it prints the `bd list` output.

#### Scenario: Ready hides blocked work
- **WHEN** a blocked issue exists
- **THEN** `beads ready` omits it from the output.

#### Scenario: Read-only commands
- **WHEN** either command runs
- **THEN** no file under the store changes and no `.beads` directory is created.

### Requirement: `beads sync` publishes only from the store

`beads sync` SHALL run `bd dolt push` in the store root only, after confirming the store root is the resolved drafting store and the store origin carries no credential. It SHALL publish ledger history to the store's Git remote and SHALL NOT push from `devcontainer-base` or to any other remote.

#### Scenario: Publish from the store
- **WHEN** `beads sync` runs
- **THEN** `bd dolt push` runs in the store root.

#### Scenario: Credential-bearing origin is refused
- **WHEN** the store origin contains `user:token@`
- **THEN** the helper exits 3 and pushes nothing.

#### Scenario: Wrong store is refused
- **WHEN** the current directory is not the resolved store
- **THEN** the helper exits 2 and pushes nothing.

### Requirement: `beads bootstrap` restores a cloned store

`beads bootstrap` SHALL run `bd bootstrap` in a cloned drafting store that carries `.openspec-store/store.yaml` and SHALL report the restored ledger. It SHALL refuse a directory that is not the resolved store and SHALL NOT create a store or a ledger.

#### Scenario: Fresh clone restores
- **WHEN** a fresh clone of the store runs `beads bootstrap`
- **THEN** the ledger issues are listed.

#### Scenario: Refused outside the store
- **WHEN** the path is not the resolved store
- **THEN** the helper exits 2 and writes nothing.

### Requirement: `beads doctor` reports the ledger state

`beads doctor` SHALL check the `bd` version, store health through `openspec store doctor`, the tracked `.beads` files, the ignored Dolt database, `core.hooksPath`, and the store ID and path, printing `OK`, `WARN`, and `FAIL` lines. It SHALL exit 1 on a failure, and `--strict` SHALL also exit 1 on a warning.

#### Scenario: Healthy store
- **WHEN** every check passes
- **THEN** every line is `OK` and the command exits 0.

#### Scenario: Failure is reported
- **WHEN** the database is not ignored
- **THEN** the line is `FAIL` and the command exits 1.

#### Scenario: Strict warnings
- **WHEN** a check warns and `--strict` is given
- **THEN** the command exits 1.

### Requirement: The `bd` CLI is a pinned prerequisite

The helper SHALL require `bd` 1.3.4 or newer, SHALL exit 1 with the required version when the CLI is missing or older, and SHALL NOT install, download, or upgrade `bd`. It SHALL read the version through `bd version`.

#### Scenario: Missing CLI
- **WHEN** `bd` is absent from `PATH`
- **THEN** the helper exits 1 and names the required version.

#### Scenario: Older CLI
- **WHEN** `bd version` reports 1.3.3
- **THEN** the helper exits 1 and names the required version.

#### Scenario: No installation
- **WHEN** the CLI is missing
- **THEN** the helper fetches and installs nothing.

### Requirement: Ledger operations are safe by default

The helper SHALL quote every path and argument it passes to `bd`, SHALL reject a prefix with a leading `-` or shell metacharacters before invoking it, SHALL NOT use `eval`, and SHALL redact userinfo and token-shaped strings from its output. It SHALL NOT commit the Dolt database.

#### Scenario: Prefix is validated
- **WHEN** the prefix starts with `-` or contains a semicolon
- **THEN** the helper exits 2 before any `bd` call.

#### Scenario: Path with spaces is quoted
- **WHEN** the store path contains spaces
- **THEN** it reaches `bd` as one quoted argument.

#### Scenario: No shell evaluation
- **WHEN** the helper builds a `bd` command
- **THEN** it uses quoted arguments or an argument array, not `eval`.

#### Scenario: Database stays uncommitted
- **WHEN** the ledger exists
- **THEN** `git status` in the store does not list the Dolt database.
