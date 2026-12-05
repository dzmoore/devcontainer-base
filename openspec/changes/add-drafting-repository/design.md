# Design

## Context

`devcontainer-base` already provides a multi-repo workspace: `repo clone` puts repositories under `/workspace/repos`, and `host-init.sh` adds `repos/` to the repository's local Git exclude. It has no first-class concept for a separate private store of docs, specs, changes, issues, and ledger evidence. OpenSpec 2.1.1 adds stores: a repository registers its `openspec/` root under an ID, commands route to it with `--store`, and the registry that maps IDs to paths is machine-local. The Beads pilot in a private pilot repository is the first consumer that needs such a store, but the capability must stand alone and must not name that repository.

See `proposal.md` for the motivation and scope.

## Goals / Non-Goals

**Goals:**
- Resolve a user-owned private drafting repository, an explicit local directory, or a local `.drafting/` fallback through one command.
- Register or verify the resolved repository as an OpenSpec store, and report its ID and paths.
- Keep private repository names, tokens, and credential-bearing URLs out of tracked public files.
- Preserve the existing `repo` helper's behavior and clone/auth path.
- Make the resolution scriptable and hermetic to test without Docker, network, or GitHub credentials.
- Give agents and the Beads pilot one stable seam: `drafting path` and its store ID.

**Non-Goals:**
- Running `bd`, managing `.beads/`, or configuring Dolt. That is the pilot's work.
- Reimplementing the OpenSpec store registry, or wrapping normal OpenSpec commands. The helper calls the CLI.
- Cloning, pulling, or pushing from OpenSpec. OpenSpec has no Git transport; the helper owns the clone and the private remote.
- Replacing the control plane's existing `.superpowers/sdd/` ledger path.
- A user-level config layer. The config is repo-local, with an env override.
- A startup-materialized pointer. Resolution is per invocation.

## Decisions

### Decision: A separate `drafting` helper, not a `repo` extension

A new `.devcontainer/bin/drafting` owns config parsing, resolution, privacy, and the fallback. `.devcontainer/bin/repo` gains only a narrow `repo visibility <slug>` primitive so the privacy check reuses the existing GitHub App auth selection. The helper calls the OpenSpec CLI for store work and never reads or writes the machine registry itself.

**Why:** `repo` is a clone/worktree helper with a stable compatibility contract. Adding config parsing and privacy policy to it raises the blast radius of a bug in drafting configuration. A separate helper is easier to test hermetically and leaves every existing `repo` command unchanged.

**Alternatives considered:**
- **Extend `repo` with `repo drafting ...`:** smallest diff, but turns the clone helper into a workspace state manager and entangles drafting tests with `repo` auth and clone paths.
- **Control-plane config plus a startup pointer:** a stable path is attractive, but `post-create.sh` would need network and privacy checks, the pointer can go stale, and the private name would live in the shared `.opencode` tree.

### Decision: `.devcontainer/drafting.json`, untracked, mode 600

The real config lives at `.devcontainer/drafting.json`. A tracked `.devcontainer/drafting.example.json` carries placeholders only. `DRAFTING_CONFIG` selects a different file; it does not change precedence. Every config source, including the one `DRAFTING_CONFIG` selects, is mode 600 and git-ignored, and the helper refuses a tracked or unignored config file.

**Why:** `.devcontainer/` is environment configuration, not the shared control plane. The private repository name must not be copied with `.opencode/`.

### Decision: Precedence CLI > environment > config > fallback, fail closed

A CLI flag wins for one invocation. `DRAFTING_REPO` supplies a remote `<owner>/<name>` slug. A local path always requires the explicit `--local` flag. The config file is next. Only when no CLI, environment, or config source exists does the helper use `.drafting/`.

**Why:** Explicit per-invocation intent must beat persisted state. An invalid CLI, environment, or config source is an error, not a reason to fall through to a less-private mode.

### Decision: Config schema

The real config is JSON with these keys. Unknown keys are errors.

```json
{
  "version": 1,
  "mode": "remote",
  "repo": "<owner>/<name>",
  "path": "/workspace/repos/<owner>/<name>",
  "store": "<store-id>",
  "openspec_root": "openspec",
  "layout": {
    "docs": "docs",
    "specs": "openspec/specs",
    "changes": "openspec/changes",
    "issues": "issues",
    "ledger": "ledger"
  },
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
```

`remote` requires `repo`, `store`, a private `visibility`, and `verified_at`; `path` defaults to `$REPO_ROOT/<owner>/<name>`. `local` requires `path` and `store`, forbids `repo`, and sets `visibility` to `local-only`. `openspec_root` defaults to `openspec`. `layout` is optional; each value is a relative path that must not contain `..` or escape the root. The lock file `.devcontainer/.drafting.lock` is ignored and removed or replaced atomically.

### Decision: The drafting repository is an OpenSpec store

The drafting store is a standalone OpenSpec repository: `openspec/config.yaml`, `openspec/specs/`, `openspec/changes/`, and a committed `.openspec-store/store.yaml` with `version: 1` and the store ID. The registration that maps the ID to the path lives in the machine-local OpenSpec store registry on each machine (outside the repository, never committed; its location follows `XDG_DATA_HOME`). The helper creates a new store with `openspec store setup <id> --path <path> --no-init-git`, registers an existing root with `openspec store register <path> --id <id> --yes`, and checks health with `openspec store doctor <id>`.

**Why:** one ID routes every drafting command, so a consumer never guesses a path for specs or changes. A standalone repository keeps the drafting specs and changes in one history, and committed metadata lets a clone register on any machine without naming the repository in a public file. The registry cannot be committed because it is per machine and would leak local paths.

### Decision: `devcontainer-base` stays store-optional

The base keeps its own `openspec/` root for the control-plane specs and changes. A drafting change runs `openspec new change <name> --store <id>`, and `status`, `validate`, and `archive` take the same flag. The base does not gain a `store:` line, does not move its specs into a drafting store, and does not require a `references: [<id>]` entry; that entry stays an optional read-only convenience in `openspec/config.yaml`.

**Why:** registering the base as a store would make the default store ambiguous and couple every control-plane command to a private path. A per-command `--store` keeps the public repository self-contained and keeps a machine without a drafting store working.

### Decision: Registration goes through the OpenSpec CLI

The helper uses three paths: `openspec store setup` for a new empty store, `openspec init --tools none` followed by `openspec store register` for an existing repository without an OpenSpec root, and `openspec store register` for an existing healthy root. It refuses a non-empty folder that is not an OpenSpec root, a duplicate ID, a store that fails `openspec store doctor`, and metadata whose `version` is not 1.

**Why:** OpenSpec owns the registry format, and `store setup` already refuses to overwrite a folder that is not a healthy root. Reimplementing either would drift on the next release and would give the helper a second source of truth about store health.

### Decision: Store IDs, paths, and slugs are untrusted

Every store ID is validated against `^[A-Za-z0-9][A-Za-z0-9._-]*$`, and a value with a leading `-`, whitespace, semicolon, or another shell metacharacter is rejected before the CLI runs. Paths and IDs are always quoted arguments, the routing flag is written `--store="$id"`, `.openspec-store/store.yaml` is parsed with a safe parser or through `openspec store list --json`, and `eval` is never used.

**Why:** the store ID reaches the CLI and the registry, and the path comes from a config file a user can edit. A value that starts with `-` becomes a flag, and an unquoted path with a space becomes two arguments; both turn a data error into a command aimed at the wrong store. A safe-ID pattern plus quoted argument arrays keeps a config value from becoming command syntax.

### Decision: Three modes, with local never called private

- `remote`: a private GitHub repository in `<owner>/<name>` form. Visibility is verified through `repo visibility`; `public` or `unknown` exits 3.
- `local`: an explicit `--local` with an absolute existing path. Labelled `local-only`; the tool cannot verify filesystem privacy.
- `fallback`: `<project>/.drafting`, a local OpenSpec store created with `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git`, mode 700, registered on this machine. Labelled local-only, unbacked, unsynced.

**Why:** The user asked for a private drafting repository and a local fallback. An arbitrary local path is useful for a user-managed store, but it must not be described as private when the tool cannot verify that.

### Decision: `init` and `ensure` write; `path` and `status` are read-only

`drafting path` prints only the requested path on stdout and never clones; `--store` prints the store ID instead. `init` validates, verifies privacy, clones if needed through `repo clone`, verifies or registers the store, then writes the config atomically. `ensure` repairs the clone and re-registers a store this machine has forgotten; `status` and `check` report the store ID, its registration, and the doctor result. `init` prints the resolved root on stdout and progress or warnings on stderr. Exit codes are 0 success, 1 operational failure, 2 usage/config error, 3 privacy refusal, 4 root unavailable.

**Why:** A resolver that clones as a side effect is unsafe in a prompt or a shell substitution. Separating the writer from the reader makes `ledger=$(drafting path --ledger)` predictable.

### Decision: `repo visibility` reuses existing auth and prints no token

`repo visibility <slug>` calls the GitHub API through the helper's existing auth selection, prints `private`, `public`, or `unknown`, and exits 0 for private and 3 for public/unknown. It never prints the token. Stdout is only the visibility word, errors are redacted, shell tracing is disabled, and the API host must match the configured GitHub server and the auth host before a token is sent. An invalid slug exits 2. GitHub Enterprise support derives the host from `GITHUB_SERVER_URL`; only github.com is covered by the hermetic test.

**Why:** Duplicating token selection in a second helper invites drift. A narrow additive subcommand keeps the auth path tested once.

### Decision: Fallback at the project root, ignored in two places

`host-init.sh` creates `<project>/.drafting` with `umask 077` and mode 700, and adds `.drafting/`, `.devcontainer/drafting.json`, and `.devcontainer/.drafting.lock` to `git rev-parse --git-path info/exclude` idempotently. The tracked `.gitignore` also carries `/.drafting/`, `/.devcontainer/drafting.json`, and `/.devcontainer/.drafting.lock` as a static guarantee. `host-init.sh` creates the fallback proactively; `use-local` and `ensure` create it on demand with `umask 077` and `chmod 700`, whether or not `host-init.sh` ran. The helper runs `git -C "$project_root" check-ignore -q .drafting` before any setup or write and refuses when it fails. It then initializes the store with `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git`, so the fallback is a registered local store rather than a loose directory, and the path is anchored to the project root even when the helper runs from a subdirectory.

**Why:** The local exclude protects clones and adopter projects without a tracked path; the tracked `.gitignore` protects this repository even if the host init did not run. Two layers are cheap and fail closed.

### Decision: Layout follows the store root

Only the store root is required. `specs` defaults to `openspec/specs` and `changes` to `openspec/changes`; `docs`, `issues`, and `ledger` remain configurable conventions. A missing store subpath is a warning in `status` and `check`, and a missing store root is an error. Each layout value resolves through `realpath` under the drafting root.

**Why:** the store owns specs and changes, so those paths follow the store root. Documents, issue notes, and ledger evidence stay conventions, because the store does not impose a document taxonomy.

### Decision: Failure modes fail closed

The helper exits 1 on a non-empty folder that is not an OpenSpec root, a store missing after a clone, an unhealthy `openspec store doctor`, a duplicate ID registered to another path, `.openspec-store/store.yaml` with a `version` other than 1, and an OpenSpec CLI older than 2.1.1. A clone that carries store metadata but no local registration is not an error: `status` reports it as unregistered, and `ensure` registers it. A registry entry that points at a missing path is reported by `status` and repaired by `ensure`.

**Why:** stores are beta in 2.1.1 and the registry is machine-local, so a fresh clone is the normal case where the store exists and the registration does not. The other cases mean two paths claim one ID or the store is unhealthy, and routing a change into either is worse than stopping.

### Decision: Atomic config and a lock for writers

`init`, `ensure`, and `use-local` take an `flock` on `.devcontainer/.drafting.lock`, validate and verify before writing, and replace `drafting.json` with an atomic rename. `use-local` writes only the config, not the drafting tree. `path` and `status` are lock-free and read the last complete file.

**Why:** Two agent sessions must not leave a half-written config or a clone that is mistaken for a valid root.

## Risks / Trade-offs

- **Private repository name in an untracked file** → Mode 600, `.git/info/exclude`, tracked `.gitignore`, and a static test that public files never contain the name.
- **Local mode is not verifiable privacy** → Label it `local-only`; never call it private; warn on every resolution.
- **A failed clone leaves a directory behind** → Report it; do not delete it automatically; `ensure` re-verifies before reuse.
- **GitHub Enterprise visibility differs** → Derive the host from `GITHUB_SERVER_URL`; mark GHE unverified in the first change and cover it with a stub in tests.
- **OpenSpec stores are beta in 2.1.1** → Pin 2.1.1, fail closed on a missing or older CLI, and re-read the store documentation before an upgrade because command names and formats may change.
- **Machine-local registry drift** → `status` reports the registration, `ensure` re-registers, and the registry is never committed.
- **Duplicate store ID across repositories** → Registration refuses the conflict and reports both paths.
- **Config anchoring to the helper project root** → A clone must invoke its own helper; document the behavior. This is intentional so clones share one drafting root.
- **Stale verification stamp** → `path` warns after seven days; `check --verify` forces a fresh privacy check. This is an accidental-leak guard, not a boundary against a local attacker who can edit the config.
- **A public file accidentally gains the private name** → A static privacy assertion scans for a synthetic fixture name, token shapes, and credential-bearing URLs; the real private name is supplied out of band from an untracked mode-600 file or environment variable and is never embedded in a tracked test. The test source itself is scanned for the real name.

## Migration Plan

No existing command changes behavior. A user who never creates `.devcontainer/drafting.json` gets the `.drafting/` store and a warning; `repo clone`, `repo worktree`, and the existing control-plane paths keep working. To adopt an existing drafting repository that already has a healthy OpenSpec root, run `drafting init --repo <owner>/<name>`, which registers the store and writes the config. A repository without an OpenSpec root needs `openspec init --tools none <path>` and `openspec store register <path> --id <id> --yes` first, or `drafting init --repo <owner>/<name> --init-store` to create the root. A new empty store uses `openspec store setup <id> --path <path> --no-init-git`. The local fallback is a store created by `drafting use-local` with `openspec store setup <local-id> --path "$project_root/.drafting" --no-init-git`, after the project-root ignore check passes. Rollback is deleting `.devcontainer/drafting.json`; fallback data is never deleted by the helper, and removing the fallback is a manual `rm -rf .drafting` after confirming it contains no wanted data.
