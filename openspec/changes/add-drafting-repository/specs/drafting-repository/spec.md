# Spec Delta

## Purpose

Resolves a user-owned private drafting repository, an explicit local directory, or a local fallback as a registered OpenSpec store holding docs, specs, changes, issues, and ledger evidence, without leaking private names or weakening Git guards.

## ADDED Requirements

### Requirement: Configuration is layered and fails closed

The helper SHALL resolve the drafting source from the CLI, then `DRAFTING_REPO`, then `.devcontainer/drafting.json`, then `<project>/.drafting`. An invalid CLI, environment, or config source SHALL fail without falling through to a less-private mode. Every config source, including `DRAFTING_CONFIG`, SHALL be mode 600 and git-ignored, and a tracked or unignored file SHALL exit 2. The config SHALL carry the store ID and `openspec_root` (default `openspec`).

#### Scenario: CLI overrides environment
- **WHEN** the CLI names a repository and `DRAFTING_REPO` names a different one
- **THEN** the helper uses the CLI source and reports it in `status`.

#### Scenario: Invalid config fails closed
- **WHEN** `.devcontainer/drafting.json` is malformed or has an unknown key
- **THEN** the helper exits 2 and does not use the fallback.

#### Scenario: Tracked config is refused
- **WHEN** `DRAFTING_CONFIG` points at a tracked or unignored file
- **THEN** the helper exits 2 and writes nothing.

#### Scenario: Missing store ID is refused
- **WHEN** the config has no store ID
- **THEN** the helper exits 2 and does not resolve a root.

### Requirement: Remote repositories require private visibility

A remote drafting repository SHALL be named `<owner>/<name>`. The helper SHALL verify private visibility before cloning or writing config, and SHALL verify and register the OpenSpec store after the clone. A public or unknown repository SHALL exit 3. A repository without an OpenSpec root SHALL require `--init-store` before `openspec init --tools none`; without that flag the helper SHALL fail and SHALL NOT create a root.

#### Scenario: Public repository is refused
- **WHEN** `repo visibility` reports `public`
- **THEN** `drafting init` exits 3, writes no config, and clones nothing.

#### Scenario: Unknown visibility is refused
- **WHEN** visibility cannot be determined because of auth, network, or a missing repository
- **THEN** the helper exits 3 and does not fall back.

#### Scenario: Private repository is accepted
- **WHEN** `repo visibility` reports `private`
- **THEN** `drafting init` clones the repository, registers the store, and writes the config.

#### Scenario: Missing store root needs an explicit flag
- **WHEN** the cloned repository has no `openspec/` root and `--init-store` is absent
- **THEN** the helper exits 1, writes no config, and creates no root.

#### Scenario: Init-store creates the root
- **WHEN** `drafting init --repo <owner>/<name> --init-store` runs on a repository without an OpenSpec root
- **THEN** the helper runs `openspec init --tools none`, then `openspec store register`, then writes the config.

#### Scenario: Registration failure leaves no config
- **WHEN** store registration fails after a successful clone
- **THEN** the helper exits 1 and writes no config.

### Requirement: `repo visibility` never prints a token

The `repo visibility` command SHALL reuse the existing auth selection, print only `private`, `public`, or `unknown` on stdout, and SHALL NOT print a token, auth header, or credential-bearing URL on stdout or stderr on success or failure. It SHALL NOT enable shell tracing. The API host SHALL match the configured GitHub server and the auth host before a token is sent.

#### Scenario: Private visibility
- **WHEN** the API reports a private repository
- **THEN** stdout is `private`, exit 0, and no token appears.

#### Scenario: Public or unknown visibility
- **WHEN** the API reports public or cannot determine visibility
- **THEN** stdout is `public` or `unknown`, exit 3, and no token appears.

#### Scenario: Invalid slug
- **WHEN** the slug is invalid
- **THEN** exit 2 and no token appears.

#### Scenario: API failure
- **WHEN** the API call fails with an auth or network error
- **THEN** stderr contains a redacted error, exit 3, and no token appears.

#### Scenario: Mismatched server host
- **WHEN** the configured GitHub server does not match the auth host
- **THEN** the command exits 3 and sends no token.

### Requirement: The drafting repository is a registered OpenSpec store

The drafting repository SHALL be a healthy OpenSpec store: an `openspec/` root plus a committed `.openspec-store/store.yaml` holding `version: 1` and the store ID. The helper SHALL create a new store with `openspec store setup`, register an existing root with `openspec store register`, and check health with `openspec store doctor`. A duplicate ID, an unhealthy store, or metadata with another version SHALL exit 1.

#### Scenario: New store setup
- **WHEN** the helper initializes a new empty drafting store
- **THEN** it runs `openspec store setup <id> --path <path> --no-init-git` and commits `.openspec-store/store.yaml`.

#### Scenario: Existing root registration
- **WHEN** the drafting repository already has a healthy OpenSpec root
- **THEN** the helper runs `openspec store register <path> --id <id> --yes` and creates no files.

#### Scenario: Cloned store registration
- **WHEN** a clone carries store metadata but this machine has no registration for the ID
- **THEN** the helper registers the store and reports the ID.

#### Scenario: Unhealthy store refused
- **WHEN** `openspec store doctor <id>` reports a problem
- **THEN** the helper exits 1 and writes no config.

#### Scenario: Duplicate ID refused
- **WHEN** the store ID is already registered to another path
- **THEN** the helper exits 1 and reports both paths.

#### Scenario: Version mismatch refused
- **WHEN** `.openspec-store/store.yaml` carries a `version` other than 1
- **THEN** the helper exits 1 and writes no config.

### Requirement: Store identifiers and paths are untrusted

The helper SHALL validate a store ID against `^[A-Za-z0-9][A-Za-z0-9._-]*$` and SHALL reject a leading `-` or any whitespace, semicolon, or shell metacharacter before invoking `openspec`. It SHALL quote every path and ID argument, pass the store as `--store="$id"`, parse `.openspec-store/store.yaml` with a safe parser or `openspec store list --json`, and SHALL NOT use `eval`.

#### Scenario: Unsafe store ID is refused
- **WHEN** the store ID contains whitespace, a semicolon, or a leading `-`
- **THEN** the helper exits 2 before invoking any `openspec` command.

#### Scenario: Store metadata has an invalid ID
- **WHEN** `.openspec-store/store.yaml` contains an ID that does not match the safe pattern
- **THEN** the helper exits 2 and does not pass the ID to the CLI.

#### Scenario: Path with spaces is quoted
- **WHEN** a valid store path contains spaces
- **THEN** the helper passes it as one quoted argument and the store is created or registered correctly.

#### Scenario: No shell evaluation
- **WHEN** the helper parses store metadata or builds an `openspec` command
- **THEN** it uses a safe parser and argument arrays or quoted arguments, not `eval`.

### Requirement: Store routing is explicit

The control plane SHALL address the drafting store with `--store <id>`, and `drafting path --store` SHALL print only the store ID. Drafting changes SHALL run `openspec new change`, `openspec status`, `openspec validate`, and `openspec archive` with that flag. `drafting path --specs` and `--changes` SHALL print paths under the store root. The helper SHALL expose the ID and SHALL NOT wrap the OpenSpec commands.

#### Scenario: Store ID is one line
- **WHEN** the store is registered
- **THEN** `drafting path --store` prints only the ID.

#### Scenario: Status reports the store
- **WHEN** `drafting status` runs
- **THEN** it reports the store ID, its registration state, and the `openspec store doctor` result.

#### Scenario: Store paths print
- **WHEN** `drafting path --changes` runs
- **THEN** it prints the `openspec/changes` path under the store root.

#### Scenario: Drafting change routes by store
- **WHEN** a drafting change is created
- **THEN** it runs `openspec new change <name> --store <id>` and the store receives the change.

### Requirement: Local mode is explicit and local-only

A configured local path SHALL require `--local` and an absolute existing path. The helper SHALL label it `local-only`, SHALL NOT describe it as private, and SHALL refuse a path that is not a healthy OpenSpec store.

#### Scenario: Local path without opt-in is rejected
- **WHEN** a local path is supplied without `--local`
- **THEN** the helper exits 2 and writes no config.

#### Scenario: Local path is labelled local-only
- **WHEN** a valid local path is supplied with `--local`
- **THEN** `status` reports `local-only` and warns that privacy is not verified.

#### Scenario: Local path without a store is refused
- **WHEN** the local path has no healthy OpenSpec store
- **THEN** the helper exits 1 and writes no config.

### Requirement: The fallback is local-only and git-ignored

The helper SHALL use `<project>/.drafting` as the fallback root. Before any store setup or write it SHALL run `git -C "$project_root" check-ignore -q .drafting` and refuse to continue when that fails. `use-local` and `ensure` SHALL create a local store with `umask 077`, mode 700, and `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git`, register it, and warn that it is local-only, unbacked, and unsynced. `path` SHALL NOT create it.

#### Scenario: No source selects an existing fallback
- **WHEN** no drafting source is configured and `<project>/.drafting` exists
- **THEN** `drafting path` prints `<project>/.drafting` and writes a local-only warning to stderr.

#### Scenario: Fallback root is absent
- **WHEN** no drafting source is configured and `<project>/.drafting` does not exist
- **THEN** `drafting path` exits 4 and creates nothing.

#### Scenario: Use-local creates the fallback store
- **WHEN** the user runs `drafting use-local` and `<project>/.drafting` does not exist
- **THEN** the helper creates it with `umask 077`, mode 700, and `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git`, and writes the config.

#### Scenario: Unignored fallback is refused
- **WHEN** `.drafting` is not ignored by Git
- **THEN** the helper exits 1 before any store setup and does not create or write it.

#### Scenario: Ignore check is anchored to the project root
- **WHEN** the helper runs from a subdirectory
- **THEN** it checks the project-root `.drafting` ignore rule, not the subdirectory's.

#### Scenario: Fallback is created at the project root
- **WHEN** the helper runs from a subdirectory and creates the fallback
- **THEN** it creates `<project>/.drafting` and does not create `<subdirectory>/.drafting`.

#### Scenario: Existing fallback data is preserved
- **WHEN** the user configures a remote repository while `.drafting` contains data
- **THEN** the helper leaves the fallback data in place and reports it as inactive.

### Requirement: `drafting path` is read-only

`drafting path` SHALL print only the requested path on stdout and SHALL NOT clone, write config, or create directories. `--store` SHALL print only the store ID. Warnings SHALL go to stderr.

#### Scenario: Missing root does not clone
- **WHEN** the configured remote is not cloned
- **THEN** `drafting path` exits 4 and creates no directory.

#### Scenario: Available root prints one path
- **WHEN** the root exists
- **THEN** `drafting path --ledger` prints one absolute path and no other stdout text.

#### Scenario: Store ID is read-only
- **WHEN** `drafting path --store` runs
- **THEN** it prints the ID and registers, clones, or writes nothing.

### Requirement: Layout follows the store root

The store root SHALL be required. `specs` SHALL default to `openspec/specs` and `changes` to `openspec/changes`; `docs`, `issues`, and `ledger` SHALL remain configurable conventions. Every layout value SHALL resolve through `realpath` under the drafting root, and a symlink that escapes SHALL exit 2. A missing store subpath SHALL warn, not fail.

#### Scenario: Layout override is honored
- **WHEN** the config sets `layout.docs` to `documents`
- **THEN** `drafting path --docs` prints the `documents` path under the root.

#### Scenario: Changes default to the store
- **WHEN** the layout has no `changes` value
- **THEN** `drafting path --changes` prints `<store root>/openspec/changes`.

#### Scenario: Missing store subpath warns
- **WHEN** the configured `changes` directory does not exist
- **THEN** `status` reports a warning and exits 0.

#### Scenario: Escaping layout is rejected
- **WHEN** a layout value contains `..` or resolves outside the drafting root
- **THEN** the helper exits 2.

#### Scenario: Symlinked layout subpath escapes
- **WHEN** `docs` is a symlink that resolves outside the drafting root
- **THEN** the helper exits 2.

### Requirement: CLI contract and exit codes

The helper SHALL provide `init`, `use-local`, `status`, `path`, `ensure`, and `check` with the documented writes. Exit codes SHALL be 0 success, 1 operational failure, 2 usage or config error, 3 privacy refusal, and 4 root unavailable. `status --json` SHALL be a stable object, and `check` SHALL print `OK`, `WARN`, and `FAIL` lines.

#### Scenario: Status JSON is stable
- **WHEN** `drafting status --json` runs
- **THEN** it prints one JSON object with source, mode, root, store ID, registration, doctor state, layout, warnings, visibility, and fallback state.

#### Scenario: Strict check fails on warnings
- **WHEN** `drafting check --strict` finds a warning
- **THEN** it exits 1.

### Requirement: Safety, version pin, and redaction

The helper SHALL reject credential-bearing origin URLs, symlinked roots, and paths that escape the configured root. It SHALL require OpenSpec 2.1.1 or newer and SHALL exit 1 when the CLI is missing, older, or reports an unhealthy store. It SHALL redact userinfo and token-shaped strings from all output, SHALL NOT enable shell tracing, and SHALL NOT commit the machine store registry. Store inputs follow the untrusted-input requirement; `eval` SHALL NOT be used.

#### Scenario: Credential-bearing origin is refused
- **WHEN** the origin URL contains `user:token@`
- **THEN** the helper exits 3 and prints only the host.

#### Scenario: Symlinked root is refused
- **WHEN** the configured path is a symlink
- **THEN** the helper exits 2 and writes no config.

#### Scenario: Older CLI is refused
- **WHEN** `openspec` is missing or older than 2.1.1
- **THEN** the helper exits 1 and names the required version.

#### Scenario: Registry stays uncommitted
- **WHEN** the helper registers a store
- **THEN** no machine-local OpenSpec registry file is added to the drafting repository.

### Requirement: Existing `repo` commands are unchanged

Adding `repo visibility` SHALL NOT change the behavior or output of existing `repo` commands. A user who never invokes `drafting` SHALL see the current clone and worktree behavior.

#### Scenario: Existing clone path is unchanged
- **WHEN** `repo clone <owner>/<repo>` runs with no drafting config
- **THEN** it clones to the same path and prints the same result as before.
