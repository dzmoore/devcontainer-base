# Testing

`test/devcontainer-smoke.sh <mode>` verifies the environment. The default smoke suite is safe to run locally: it copies the repository to `$HOME/.dc-smoke` by default, prefixes the repository's named volumes with `dcsmoke-<run-id>-`, and never touches the real repository's container or volumes. The `*-real` modes are the exception; they target the container you pass in `CID`.

The [README](../README.md) covers starting the container. The four sections below cover the checks on it.

## Quick checks

These do not build or start a container:

```bash
test/devcontainer-smoke.sh guard
test/devcontainer-smoke.sh static
test/devcontainer-smoke.sh app-token
```

## Full suite

```bash
test/devcontainer-smoke.sh all
test/devcontainer-smoke.sh cleanup
```

`all` runs the guard self-test, static checks, GitHub App token tests, image build, pre- and post-create smoke tests, PTY paste tests, idempotency, container recreation, fresh-volume tests, and the timezone override and invalid-zone checks. It can take several minutes and requires Docker plus the Dev Containers CLI. It leaves the disposable copy and volumes in place for inspection; run `cleanup` when you are done.

The PTY test covers raw paste, bracketed paste, heredocs, `TERM` fallback, and `stty -ixon` across `xterm-ghostty`, `dumb`, and `xterm-256color`.

The runtime smoke suite also clones a hermetic local bare remote with `repo clone`, creates a worktree with `repo worktree`, and asserts both paths. It uses a temporary `REPO_ROOT` and a `file://` URL, so it needs no network access or GitHub credentials.

Timezone coverage is layered: `static` checks the Dockerfile default, `tzdata`, and the post-create block; `pre` proves the image is correct with `--skip-post-create`; `up`, `smoke`, and `idempotent` prove the reconciled runtime state. The offset assertions use fixed UTC instants in July and January, so they exercise daylight saving rules without depending on the current date.

The tests use Python 3 on the host for JSON parsing and the PTY paste test, and Python 3 plus OpenSSL for the GitHub App token tests. They target Linux, macOS, or WSL. The focused smoke scripts need `openspec` 2.1.1 and `git` on PATH; the container modes still need Docker and the Dev Containers CLI. Set `SMOKE_ROOT` to move the disposable copy, `REPO` to test another checkout, or `CID` to target an existing container.

## Test modes

| Mode | What it does |
| --- | --- |
| `guard` | Verifies destructive-operation guards reject unsafe paths and volume prefixes |
| `static` | Validates JSON, feature lock, environment, mounts, Dockerfile, and shell syntax, then runs the focused smoke scripts `test/agents-smoke.sh`, `test/skills-smoke.sh`, `test/openspec-smoke.sh`, `test/openspec-workflow-smoke.sh`, `test/docs-smoke.sh`, `test/git-safe-directory-test.sh`, and `test/host-init-test.sh` (the `T1j host-init` case); requires `openspec` 2.1.1 and `git` on PATH |
| `app-token` | Runs the host-side GitHub App token tests; no container or real GitHub API needed |
| `build` | Runs `static`, then builds the image and Dev Container Features |
| `pre` | Starts the container with `--skip-post-create` and checks base tooling |
| `up` | Starts the container with post-create and runs the runtime smoke test |
| `smoke` | Runs the runtime smoke test against the last container |
| `smoke-real` | Runs the runtime smoke test against the container in `CID` |
| `paste` | Runs the PTY paste regression against the last container |
| `paste-real` | Runs the PTY paste regression against the container in `CID` |
| `idempotent` | Runs `post-create.sh` twice and checks `.bashrc` and timezone-state stability |
| `recreate` | Starts the container, writes a `cli.json` sentinel into `~/.config/opencode`, recreates it with a second `devcontainer up`, and asserts that the sentinel and the control-plane symlinks survived, then runs the smoke test again |
| `fresh` | Removes test volumes, recreates the container, and runs the smoke test |
| `tz` | Applies a `containerEnv.TZ=Asia/Tokyo` override with and without post-create, then rejects invalid zones; requires a prior `build` (or `all`), as the other container modes do |
| `cleanup` | Removes the test container, volumes, and disposable copy |
| `all` | Runs every lifecycle mode from `guard` through `tz` (excludes `smoke-real`, `paste-real`, and `cleanup`) |

## Test an existing container

If you already have a container and want to run the runtime or paste checks against it:

```bash
CID=<container-id> test/devcontainer-smoke.sh smoke-real
CID=<container-id> test/devcontainer-smoke.sh paste-real
```

> [!NOTE]
> `smoke-real` requires `TZ` in the container environment. Containers created before the timezone change have no `ENV TZ` and fail the new `env: TZ` check until they are recreated.
>
> New-format containers also need `/workspace/repos` and `/worktrees` as a symlink to it; recreate older containers so `post-create.sh` can apply both. The local `repo clone`/`repo worktree` exercise uses the hermetic bare remote created in the disposable copy, so it runs only in the `prepare_copy` modes and is skipped for `smoke-real`.

[Back to the README](../README.md).
