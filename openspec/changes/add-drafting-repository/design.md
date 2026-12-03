# Design

## Context

`devcontainer-base` already provides a multi-repo workspace: `repo clone` puts repositories under `/workspace/repos`, and `host-init.sh` adds `repos/` to the repository's local Git exclude. It has no first-class concept for a separate private store of docs, specs, issues, and ledger evidence. The Beads pilot in the private pilot repository is the first consumer that needs such a store, but the capability must stand alone and must not name that repository.

See `proposal.md` for the motivation and scope.

## Goals / Non-Goals

**Goals:**
- Resolve a user-owned private drafting repository, an explicit local directory, or a local `.drafting/` fallback through one command.
- Keep private repository names, tokens, and credential-bearing URLs out of tracked public files.
- Preserve the existing `repo` helper's behavior and clone/auth path.
- Make the resolution scriptable and hermetic to test without Docker, network, or GitHub credentials.
- Give agents and the Beads pilot one stable seam: `drafting path`.

**Non-Goals:**
- Running `bd`, managing `.beads/`, or configuring Dolt. That is the pilot's work.
- Creating or requiring an `openspec/` root in the drafting repository.
- Replacing the control plane's existing `.superpowers/sdd/` ledger path.
- A user-level config layer. The config is repo-local, with an env override.
- A startup-materialized pointer. Resolution is per invocation.

## Decisions

### Decision: A separate `drafting` helper, not a `repo` extension

A new `.devcontainer/bin/drafting` owns config parsing, resolution, privacy, and the fallback. `.devcontainer/bin/repo` gains only a narrow `repo visibility <slug>` primitive so the privacy check reuses the existing GitHub App auth selection.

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
  "layout": {
    "docs": "docs",
    "specs": "openspec/specs",
    "issues": "issues",
    "ledger": "ledger"
  },
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
```

`remote` requires `repo`, a private `visibility`, and `verified_at`; `path` defaults to `$REPO_ROOT/<owner>/<name>`. `local` requires `path`, forbids `repo`, and sets `visibility` to `local-only`. `layout` is optional; each value is a relative path that must not contain `..` or escape the root. The lock file `.devcontainer/.drafting.lock` is ignored and removed or replaced atomically.

### Decision: Three modes, with local never called private

- `remote`: a private GitHub repository in `<owner>/<name>` form. Visibility is verified through `repo visibility`; `public` or `unknown` exits 3.
- `local`: an explicit `--local` with an absolute existing path. Labelled `local-only`; the tool cannot verify filesystem privacy.
- `fallback`: `<project>/.drafting`, created mode 700. Labelled local-only, unbacked, unsynced.

**Why:** The user asked for a private drafting repository and a local fallback. An arbitrary local path is useful for a user-managed store, but it must not be described as private when the tool cannot verify that.

### Decision: `init` and `ensure` write; `path` and `status` are read-only

`drafting path` prints only the requested path on stdout and never clones. `init` validates, verifies privacy, clones if needed through `repo clone`, verifies the clone, then writes the config atomically. `ensure` repairs or clones; `status` and `check` report. `init` prints the resolved root on stdout and progress or warnings on stderr. `path` prints only the requested path on stdout. Exit codes are 0 success, 1 operational failure, 2 usage/config error, 3 privacy refusal, 4 root unavailable.

**Why:** A resolver that clones as a side effect is unsafe in a prompt or a shell substitution. Separating the writer from the reader makes `ledger=$(drafting path --ledger)` predictable.

### Decision: `repo visibility` reuses existing auth and prints no token

`repo visibility <slug>` calls the GitHub API through the helper's existing auth selection, prints `private`, `public`, or `unknown`, and exits 0 for private and 3 for public/unknown. It never prints the token. Stdout is only the visibility word, errors are redacted, shell tracing is disabled, and the API host must match the configured GitHub server and the auth host before a token is sent. An invalid slug exits 2. GitHub Enterprise support derives the host from `GITHUB_SERVER_URL`; only github.com is covered by the hermetic test.

**Why:** Duplicating token selection in a second helper invites drift. A narrow additive subcommand keeps the auth path tested once.

### Decision: Fallback at the project root, ignored in two places

`host-init.sh` creates `<project>/.drafting` with `umask 077` and mode 700, and adds `.drafting/`, `.devcontainer/drafting.json`, and `.devcontainer/.drafting.lock` to `git rev-parse --git-path info/exclude` idempotently. The tracked `.gitignore` also carries `/.drafting/`, `/.devcontainer/drafting.json`, and `/.devcontainer/.drafting.lock` as a static guarantee. `host-init.sh` creates the fallback proactively; `use-local` and `ensure` create it on demand; both are idempotent. The helper refuses to create or write the fallback if `git -C "$project_root" check-ignore -q .drafting` fails.

**Why:** The local exclude protects clones and adopter projects without a tracked path; the tracked `.gitignore` protects this repository even if the host init did not run. Two layers are cheap and fail closed.

### Decision: Conventional, optional layout

Only the root is required. `docs`, `specs` (default `openspec/specs`), `issues`, and `ledger` are configurable conventions. A missing subdirectory is a warning in `status` and `check`, not an error. The helper does not create an OpenSpec root in the drafting repository.

**Why:** the private pilot repository has no `openspec/` root and must not be forced to add one. The capability resolves locations; it does not impose a document taxonomy.

### Decision: Atomic config and a lock for writers

`init`, `ensure`, and `use-local` take an `flock` on `.devcontainer/.drafting.lock`, validate and verify before writing, and replace `drafting.json` with an atomic rename. `use-local` writes only the config, not the drafting tree. `path` and `status` are lock-free and read the last complete file.

**Why:** Two agent sessions must not leave a half-written config or a clone that is mistaken for a valid root.

## Risks / Trade-offs

- **Private repository name in an untracked file** → Mode 600, `.git/info/exclude`, tracked `.gitignore`, and a static test that public files never contain the name.
- **Local mode is not verifiable privacy** → Label it `local-only`; never call it private; warn on every resolution.
- **A failed clone leaves a directory behind** → Report it; do not delete it automatically; `ensure` re-verifies before reuse.
- **GitHub Enterprise visibility differs** → Derive the host from `GITHUB_SERVER_URL`; mark GHE unverified in the first change and cover it with a stub in tests.
- **Config anchoring to the helper project root** → A clone must invoke its own helper; document the behavior. This is intentional so clones share one drafting root.
- **Stale verification stamp** → `path` warns after seven days; `check --verify` forces a fresh privacy check. This is an accidental-leak guard, not a boundary against a local attacker who can edit the config.
- **A public file accidentally gains the private name** → A static privacy assertion scans for a synthetic fixture name, token shapes, and credential-bearing URLs; the real private name is supplied out of band from an untracked mode-600 file or environment variable and is never embedded in a tracked test. The test source itself is scanned for the real name.

## Migration Plan

No existing command changes behavior. A user who never creates `.devcontainer/drafting.json` gets the `.drafting/` fallback and a warning; `repo clone`, `repo worktree`, and the existing control-plane paths keep working. To adopt a remote drafting repository, run `drafting init --repo <owner>/<name>`; to use the fallback deliberately, run `drafting use-local`. Rollback is deleting `.devcontainer/drafting.json`; fallback data is never deleted by the helper. Removing the fallback is a manual `rm -rf .drafting` after confirming it contains no wanted data.
