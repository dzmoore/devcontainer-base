# Spec Delta

## Purpose

Resolves a user-owned private drafting repository, an explicit local directory, or a local fallback as the place where docs, specs, issues, and ledger evidence live, without leaking private names or weakening Git guards.

## ADDED Requirements

### Requirement: Configuration is layered and fails closed

The helper SHALL resolve the drafting source from the CLI, then `DRAFTING_REPO`, then `.devcontainer/drafting.json`, then `<project>/.drafting`. An invalid CLI, environment, or config source SHALL fail without falling through to a less-private mode. Every config source, including `DRAFTING_CONFIG`, SHALL be mode 600 and git-ignored. The helper SHALL refuse a tracked or unignored config file.

#### Scenario: CLI overrides environment
- **WHEN** the CLI names a repository and `DRAFTING_REPO` names a different one
- **THEN** the helper uses the CLI source and reports it in `status`.

#### Scenario: Invalid config fails closed
- **WHEN** `.devcontainer/drafting.json` is malformed or has an unknown key
- **THEN** the helper exits 2 and does not use the fallback.

#### Scenario: Tracked config is refused
- **WHEN** `DRAFTING_CONFIG` points at a tracked or unignored file
- **THEN** the helper exits 2 and writes nothing.

### Requirement: Remote repositories require private visibility

A remote drafting repository SHALL be named `<owner>/<name>`. The helper SHALL verify that the repository is private before writing config or cloning. A public or unknown repository SHALL exit 3.

#### Scenario: Public repository is refused
- **WHEN** `repo visibility` reports `public`
- **THEN** `drafting init` exits 3, writes no config, and clones nothing.

#### Scenario: Unknown visibility is refused
- **WHEN** visibility cannot be determined because of auth, network, or a missing repository
- **THEN** the helper exits 3 and does not fall back.

#### Scenario: Private repository is accepted
- **WHEN** `repo visibility` reports `private`
- **THEN** `drafting init` may clone and write the config.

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

### Requirement: Local mode is explicit and local-only

A configured local path SHALL require `--local` and an absolute existing path. The helper SHALL label it `local-only` and SHALL NOT describe it as private.

#### Scenario: Local path without opt-in is rejected
- **WHEN** a local path is supplied without `--local`
- **THEN** the helper exits 2 and writes no config.

#### Scenario: Local path is labelled local-only
- **WHEN** a valid local path is supplied with `--local`
- **THEN** `status` reports `local-only` and warns that privacy is not verified.

### Requirement: The fallback is local-only and git-ignored

With no CLI, environment, or config source, the helper SHALL treat `<project>/.drafting` as the fallback root. `use-local` and `ensure` SHALL create it with mode 700 and warn that it is local-only, unbacked, and unsynced. `path` SHALL NOT create it. It SHALL refuse to create or write the fallback when `git -C "$project_root" check-ignore -q .drafting` fails.

#### Scenario: No source selects an existing fallback
- **WHEN** no drafting source is configured and `<project>/.drafting` exists
- **THEN** `drafting path` prints `<project>/.drafting` and writes a local-only warning to stderr.

#### Scenario: Fallback root is absent
- **WHEN** no drafting source is configured and `<project>/.drafting` does not exist
- **THEN** `drafting path` exits 4 and creates nothing.

#### Scenario: Use-local creates the fallback
- **WHEN** the user runs `drafting use-local` and `<project>/.drafting` does not exist
- **THEN** the helper creates it with mode 700 and writes the config.

#### Scenario: Unignored fallback is refused
- **WHEN** `.drafting` is not ignored by Git
- **THEN** the helper exits 1 and does not create or write it.

#### Scenario: Ignore check is anchored to the project root
- **WHEN** the helper runs from a subdirectory
- **THEN** it checks the project-root `.drafting` ignore rule, not the subdirectory's.

#### Scenario: Existing fallback data is preserved
- **WHEN** the user configures a remote repository while `.drafting` contains data
- **THEN** the helper leaves the fallback data in place and reports it as inactive.

### Requirement: `drafting path` is read-only

`drafting path` SHALL print only the requested absolute path on stdout and SHALL NOT clone, write config, or create directories. Warnings SHALL go to stderr.

#### Scenario: Missing root does not clone
- **WHEN** the configured remote is not cloned
- **THEN** `drafting path` exits 4 and creates no directory.

#### Scenario: Available root prints one path
- **WHEN** the root exists
- **THEN** `drafting path --ledger` prints one absolute path and no other stdout text.

### Requirement: Layout roots are conventional and optional

The helper SHALL default `docs`, `specs`, `issues`, and `ledger` to `docs`, `openspec/specs`, `issues`, and `ledger`. The roots SHALL be configurable relative paths that cannot escape the drafting root. Missing roots SHALL warn rather than fail. Each layout subpath SHALL resolve through `realpath` under the drafting root; a symlinked subpath that escapes the root SHALL exit 2. The helper SHALL NOT require an `openspec/` root in the drafting repository.

#### Scenario: Layout override is honored
- **WHEN** the config sets `layout.docs` to `documents`
- **THEN** `drafting path --docs` prints the `documents` path under the root.

#### Scenario: Missing root warns
- **WHEN** the configured `issues` directory does not exist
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
- **THEN** it prints one JSON object with source, mode, root, layout, warnings, visibility, and fallback state.

#### Scenario: Strict check fails on warnings
- **WHEN** `drafting check --strict` finds a warning
- **THEN** it exits 1.

### Requirement: Safety and redaction

The helper SHALL reject credential-bearing origin URLs, symlinked roots, and paths that escape the configured root. It SHALL redact userinfo and token-shaped strings from all output and SHALL NOT enable shell tracing.

#### Scenario: Credential-bearing origin is refused
- **WHEN** the origin URL contains `user:token@`
- **THEN** the helper exits 3 and prints only the host.

#### Scenario: Symlinked root is refused
- **WHEN** the configured path is a symlink
- **THEN** the helper exits 2 and writes no config.

### Requirement: Existing `repo` commands are unchanged

Adding `repo visibility` SHALL NOT change the behavior or output of existing `repo` commands. A user who never invokes `drafting` SHALL see the current clone and worktree behavior.

#### Scenario: Existing clone path is unchanged
- **WHEN** `repo clone <owner>/<repo>` runs with no drafting config
- **THEN** it clones to the same path and prints the same result as before.
