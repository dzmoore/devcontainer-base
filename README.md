<div align="center">

<img src="assets/icon.svg" alt="devcontainer-base icon" width="96" />

# devcontainer-base

A reusable Dev Container that turns a fresh checkout into a ready-to-code Linux environment for polyglot, cloud-native, and AI-assisted work.

[![Dev Containers](https://img.shields.io/badge/Dev_Containers-spec-2753E3?style=flat-square&logo=visualstudiocode&logoColor=white)](https://containers.dev)
[![Debian 12](https://img.shields.io/badge/Debian-12-A81D33?style=flat-square&logo=debian&logoColor=white)](https://www.debian.org)
[![OpenCode](https://img.shields.io/badge/OpenCode-2.6.7-000000?style=flat-square)](https://opencode.ai)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue?style=flat-square)](LICENSE)

</div>

## Quick start

### Prerequisites

- [Docker](https://docs.docker.com/get-docker/) (Docker Desktop or Docker Engine).
- One of:
  - [VS Code](https://code.visualstudio.com/) with the [Dev Containers extension](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers).
  - The [Dev Containers CLI](https://github.com/devcontainers/cli): `npm install -g @devcontainers/cli`.

> [!NOTE]
> The secret mounts in `devcontainer.json` use `${localEnv:HOME}`. On Windows, use WSL or make sure `HOME` is set in the environment where the Dev Containers tooling runs. The Dockerfile supports `amd64` and `arm64`; the pinned Neovim, yq, kubectl, Helm, and OpenSpec downloads fail fast on other architectures.

### Open this repository

Clone the repository and start the container:

```bash
git clone https://github.com/dzmoore/devcontainer-base.git
cd devcontainer-base
devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . bash
```

The first build downloads the base image, Dev Container Features, and pinned tools, so it can take several minutes. In VS Code, open the folder and run **Dev Containers: Reopen in Container** from the command palette.

### Use it in your project

Copy both configuration directories into the project you want to develop:

```bash
git clone --depth 1 https://github.com/dzmoore/devcontainer-base.git /tmp/devcontainer-base
mkdir -p .devcontainer .opencode
cp -R /tmp/devcontainer-base/.devcontainer/. .devcontainer/
cp -R /tmp/devcontainer-base/.opencode/. .opencode/
rm -rf /tmp/devcontainer-base
```

If the project already has a `.devcontainer/` or `.opencode/`, merge the files instead of overwriting them. Then update the `"name"` in `devcontainer.json` if you like, and reopen the project in the container. The rest of the configuration is self-contained.

This base has no `openspec/` root, and its own planning artifacts live in the configured drafting store (see [Drafting store and Beads](#drafting-store-and-beads)). A project that copies `.devcontainer/` and `.opencode/` and wants a repository-local planning root needs its own OpenSpec root: run `openspec init --tools opencode --scope project --profile core` once inside the container after the copy. The command creates `openspec/config.yaml`, `openspec/changes/`, `openspec/specs/`, and the six `openspec-*` skills under `.agents/skills/`. The control plane stops when the resolved planning root is missing instead of creating one. Do not run `openspec init` in this base; the [drafting-store migration note](docs/migrations/2026-12-07-drafting-store.md) moves an existing base checkout off its local root. Existing adopter checkouts need the steps in [`docs/migrations/2026-11-20-openspec.md`](docs/migrations/2026-11-20-openspec.md).

> [!TIP]
> If you use [`degit`](https://github.com/Rich-Harris/degit), copy both configuration directories: `npx degit dzmoore/devcontainer-base/.devcontainer .devcontainer` and `npx degit dzmoore/devcontainer-base/.opencode .opencode`.

### Optional: host secrets

Two read-only bind mounts make host-side configuration and secrets available inside the container:

- `~/.devcontainer/github/` provides GitHub credentials. `.env` can hold `GITHUB_TOKEN` for `gh` and the `post-create.sh` Helm `ghcr.io` login, plus the GitHub App variables. `app.pem` holds the App private key.
- `~/.devcontainer/opencode/` provides the host MCP and agent overlay mounted at `/etc/opencode`; see [Host MCP and agent overrides](docs/configuration.md#host-mcp-and-agent-overrides).

Create the files on the host before the first launch:

```bash
mkdir -p ~/.devcontainer/github
chmod 700 ~/.devcontainer/github
printf 'GITHUB_TOKEN=%s\n' "$GITHUB_TOKEN" > ~/.devcontainer/github/.env
chmod 600 ~/.devcontainer/github/.env
```

To use the GitHub App flow instead of, or in addition to, the PAT, put the App variables in the same `.env` and place the private key at `~/.devcontainer/github/app.pem`; see [GitHub App tokens](docs/configuration.md#github-app-tokens). The existing `/home/developer/.dc/github/.env` path does not change because the whole directory is mounted read-only.

The GitHub `.env` is mounted read-only and sourced by interactive bash shells. If you do not need it, remove the corresponding entry from `mounts` in `devcontainer.json`.

> [!IMPORTANT]
> Create the GitHub directory and files before the first launch. The GitHub source is a directory mount; Docker may create a missing directory for it.

The legacy `~/.devcontainer/brave/.env` is no longer mounted, and `post-create.sh` no longer adds a `brave env` loader to `.bashrc`. MCP hosts read the Brave key from the overlay secret file `~/.devcontainer/opencode/secrets/brave_api_key`, which the example server references as `{file:/etc/opencode/secrets/brave_api_key}`. After you confirm the overlay secret works, remove the old file.

### Working with multiple repositories

`host-init.sh` creates `repos/` in the project root and adds `repos/` to the repository's real git exclude (`git rev-parse --git-path info/exclude`), so clones never show up as untracked files. The workspace bind mount exposes that directory as `/workspace/repos`, and `/worktrees` is a compatibility symlink to the same path. Clones are ordinary workspace files, so they persist without a named volume.

Use the `repo` helper, which `post-create.sh` symlinks into `~/.local/bin`:

```bash
repo clone dzmoore/provider-confluent --upstream crossplane-contrib/provider-confluent
repo switch main
repo switch --create feature/my-change
repo pr 123
repo worktree experiment feature/experiment
repo list
```

- `repo clone <owner>/<repo>` clones to `/workspace/repos/<owner>/<repo>`; `--upstream` adds an `upstream` remote and fetches it. It also accepts a `file://` URL or absolute path, which is useful for local bare remotes.
- `repo fork <upstream-owner>/<repo> <fork-owner>` clones the fork and adds the upstream.
- `repo switch <branch>` uses `git switch`; pass `--create` to create the branch.
- `repo pr <number>` runs `gh pr checkout`.
- `repo worktree <name> <branch>` creates `/workspace/repos/.worktrees/<owner>/<repo>/<name>`.
- `repo list` prints each clone, its branch, and whether it is dirty.
- `repo visibility <owner>/<name>` prints `private`, `public`, or `unknown` and exits 3 for public or unknown. The private-visibility check is additive: it reuses the existing auth selection, prints no token, and leaves the other `repo` commands unchanged.

`repo` uses the GitHub App helper when the `GITHUB_APP_*` variables are present in the environment or the env file. The repo helper reads `GITHUB_APP_ENV_FILE` first, then `GITHUB_ENV_FILE`, then `~/.dc/github/.env`, and passes the same file to `gh-app-token check`. `gh-app` performs the clone (`gh repo clone`) and `gh pr checkout`; `gh-app-token git-credential` authenticates network `fetch`. If the App is configured but the check fails, the command prints the error and stops instead of silently downgrading. Without App variables it sources the same env file when `GITHUB_TOKEN` is unset, exports `GH_TOKEN`, and uses plain `gh`/`git`. Tokens are never written into a remote URL.

Earlier versions mounted a named `worktrees` volume at `/worktrees`. Move any clones or worktrees you want to keep into `/workspace/repos`, remove the `source=worktrees` mount from `devcontainer.json`, and recreate the container. After moving a worktree, run `git worktree repair` in the main clone so Git records the new path:

```bash
git worktree repair /workspace/repos/<owner>/<repo>/<worktree-name>
```

If `/worktrees` is still an old volume mountpoint or a non-empty directory, `post-create.sh` prints a migration warning and leaves it untouched. A fresh container creates `/worktrees` as a symlink to `/workspace/repos`.

## How this project works

The repository is a base configuration, not a published container image. It has two layers. The Dev Container layer (the image, Dev Container Features, and shell) makes the environment. The OpenCode control plane (agents, skills, OpenSpec, the drafting store, and the Beads ledger) runs the work inside it.

### Control plane and agent workflow

`.opencode/` is the canonical control plane. `post-create.sh` symlinks its global config, agents, and skills into `~/.config/opencode/`, so the workspace and every clone under `/workspace/repos` use the same agents and skills.

![Control-plane workflow with OpenSpec planning, Beads task tracking, model tier choice, and validation gates](docs/diagrams/control-plane-workflow.png)

The diagram covers the orchestrator's OpenSpec change and Beads issue planning, the tier decision, and the validator PASS and FAIL/rework loop into the copy-writer and security-reviewer gates. The agent table below lists the specialist roles that are not drawn as boxes.

[Editable Excalidraw source](docs/diagrams/control-plane-workflow.excalidraw)

The base has no local `openspec/` root, and its control-plane specs and changes live in its source store at `<drafting root>/stores/<store-id>/`. `.devcontainer/Dockerfile` installs the pinned OpenSpec 2.1.1 standalone binary at `/usr/local/bin/openspec`, so the CLI does not depend on the nvm-managed Node.js. `post-create.sh` verifies the exact `2.1.1` version instead of installing it.

Resolve the planning root and store ID from the helper before planning:

```bash
store_root="$(drafting path --store-root)"
store_id="$(drafting path --store)"
```

If the installed `drafting` symlink predates the drafting-store change, use the checkout copy (`./.devcontainer/bin/drafting path --store-root` and `./.devcontainer/bin/drafting path --store`) or rebuild and reopen the container so the installed command has the store layout and commands.

Read changes under `<store_root>/openspec/changes/<change>/` and pass `--store "$store_id"` on every OpenSpec command. `drafting path --store-root` exits 4 when no store is configured; stop and fix the configuration instead of creating a root. The base never creates a local `openspec/` root and never adds a `store:` line to a local config. Existing checkouts need the steps in [`docs/migrations/2026-12-07-drafting-store.md`](docs/migrations/2026-12-07-drafting-store.md).

Use `/openspec-propose` to create a change in the store. The change holds `proposal.md` with the what and why, plus the delta specs under `<store root>/openspec/changes/<change>/specs/<capability>/spec.md`. `design.md` records the approach when the change is architectural or cross-cutting, and `tasks.md` lists the ordered tasks, each with its failing test and verification command. Do not run `openspec propose` as a shell command.

`orchestrator` is the only primary agent and the default. It owns the request, plan, task ledger, delegation, approvals, and final report. The other ten agents are subagents:

| Agent | Responsibility |
| --- | --- |
| `orchestrator` | Request, plan, ledger, delegation, approvals, and final report |
| `research` | Current web evidence and cited notes under `research/` |
| `copy-writer` | Finished prose and Excalidraw diagrams |
| `design` | Economical default tier: two to four options, trade-offs, a recommendation, and a test strategy |
| `design-intelligent` | Intelligent tier for high-complexity or high-risk escalation: the same design work as `design` |
| `rubber-duck` | Adversarial critique with severity-ranked findings |
| `task-enumerator` | Ordered, independently testable TDD tasks |
| `implementer` | Economical default tier: red-green-refactor implementation with red and green evidence |
| `implementer-intelligent` | Intelligent tier for high-complexity or high-risk escalation: the same implementation work as `implementer` |
| `validator` | Independent test rerun and acceptance review with a PASS or FAIL verdict |
| `security-reviewer` | Threat model and security review of the branch and host configuration |

Design and implementation dispatches use the economical default tier (`design` and `implementer`), with an intelligent sibling tier (`design-intelligent` and `implementer-intelligent`) for high-complexity or high-risk escalation. An explicit user economical-only override restricts those dispatches to `design` and `implementer`. The selection policy and dated cost and performance figures are in [Design and implementation model tiers](docs/configuration.md#design-and-implementation-model-tiers).

Read-only worker permissions are a guardrail, not a sandbox. They deny writes, shell, web, external directories, and session or worktree tools where the role does not need them, but a trusted host overlay or a cloned repository can still change policy.

The orchestrator delegates in this order:

1. Intake: restate the request and identify the target repository.
2. Research and design: dispatch `research` when current external evidence is needed, a design-role worker (`design` or `design-intelligent`, per the tier policy) for options, and `rubber-duck` to attack the chosen proposal.
3. Planning: dispatch `task-enumerator` for ordered tasks, then capture the approved work with `/openspec-propose`.
4. Execution: dispatch one implementer-role worker per task (`implementer` or `implementer-intelligent`, per the tier policy) and `validator` after each task. The implementer reports RED and GREEN evidence. Do not run implementers in parallel on shared files.
5. Documentation gate: after behavior is verified, `copy-writer` updates the affected documents. Any change in behavior, command, path, permission, or policy needs a matching document change. `copy-writer` cannot edit `.opencode/**`, code, or tests; an implementer writes those and `copy-writer` reviews the prose.
6. Final gates: `validator` runs the full suite on the final tree, `security-reviewer` reviews the branch and host configuration, and `openspec validate <change> --strict --store "$store_id"` runs as supporting evidence.
7. Merge and push only with explicit user approval.

`openspec archive <change> --store "$store_id"` folds a completed change's delta specs into `<store root>/openspec/specs/`. The base's CLI commands are `openspec new change`, `openspec status`, `openspec instructions`, `openspec validate`, and `openspec archive`, each carrying `--store "$store_id"`. An adopter project with its own `openspec/` root runs its own `openspec` commands without `--store`; the base never creates a local root. OpenSpec verification (`openspec validate <change> --strict --store "$store_id"`) is advisory and never replaces `validator` or the test suite.

`build` and `plan` are disabled in `.opencode/opencode.global.json` so `orchestrator` is the only primary. Re-enable either one by removing its `disabled` entry from the `agents` object and starting a new session; existing sessions keep the agent they stored.

One maintainer-only script verifies the vendored writing trees. `scripts/update-writing-skills.sh --check` compares the technical-writer and Elements of Style trees with their pinned commits. It needs network access and does not run in `post-create.sh` or the smoke suite. The six `openspec-*` skills under `.agents/skills/` are tracked, inert prompt assets; the rootless base does not run `openspec update` and does not create a local `openspec/` root.

### Drafting store and Beads

The base is rootless: it has no local `openspec/` root and no tracked `.openspec-store/` path. Its planning root is the store root that `drafting path --store-root` resolves, and its control-plane specs and changes live in its source store at `<drafting root>/stores/<store-id>/`. The base carries no `store:` line because it has no local OpenSpec config.

A drafting repository is a container of stores. Each source repository gets one OpenSpec store at `<drafting root>/stores/<store-id>/`: an `openspec/` root plus a committed `.openspec-store/store.yaml` with `version: 1` and the store ID. `store_path` in the untracked config selects the store directory under the drafting root. A fresh clone carries the store metadata but no machine registration; `drafting status` reports it as unregistered and `drafting ensure` registers it. The command set, the remote and local modes, and the `.drafting/` fallback are in [Drafting repository](docs/configuration.md#drafting-repository).

Existing checkouts need the steps in [`docs/migrations/2026-12-07-drafting-store.md`](docs/migrations/2026-12-07-drafting-store.md).

The Beads ledger runs through `.devcontainer/bin/beads`, which resolves the store with the checkout's own `drafting` helper: `beads init`, `beads status`, `beads ready`, `beads sync`, `beads bootstrap`, `beads doctor`, and `beads issue`. The image installs `bd` 1.3.4. The helper runs it against the store, so the base checkout carries no `.beads/` directory and no Dolt configuration. The task ledger lives in the drafting store, at the path `drafting path --ledger` prints, not in the base checkout. See [Beads ledger](docs/configuration.md#beads-ledger).

### Test-driven development

Every code, configuration, script, and testable infrastructure change uses red-green-refactor and starts with a failing test. The `implementer` writes the smallest test that expresses the required behavior, runs it and watches it fail for the intended reason, writes the smallest change that makes it pass, then refactors without changing behavior. It records the red command and output and the green command and output in the task report, and `validator` checks that the test exists and that the red output failed for the intended reason.

A task is done when the new test passes and the existing suite still passes. "I tested it manually" is not a substitute for a red test.

Exceptions require explicit user approval. The orchestrator records the approval, scope, and reason in the task ledger and the pull request. Neither the orchestrator nor the implementer may approve its own exception. Documentation and prose use the writing skills and a review pass instead of TDD, but their links, commands, and claims must still be checked.

## What's included

| Area | Details |
| --- | --- |
| **Base** | `debian:bookworm-slim`, non-root `developer` user (UID/GID 1000 by default), passwordless sudo, `en_US.UTF-8` locale, `TZ=America/Los_Angeles` (US/Pacific, overridable with `DEVCONTAINER_TZ`), `tzdata`, bash |
| **Languages** | Node.js 26.13.1 with npm through nvm 0.41.0 in the image, plus Bun, Python 3 with uv, and Go from Dev Container Features |
| **Containers** | Docker-in-Docker, Docker Compose, Buildx |
| **Kubernetes** | kubectl, Helm, kind, kubectx, kubens |
| **CLI tools** | git, GitHub CLI (`gh`), fzf, ripgrep (`rg`), Glow (`glow`) with `less` pager, curl, OpenSSH client, unzip, zip, yq |
| **AI & workflow** | OpenCode 2.6.7, OpenSpec 2.1.1, Neovim 0.12.6, Starship 1.27.0 |
| **Rendering** | Firefox ESR (headless) for the official Excalidraw CLI and PNG diagram rendering |
| **Shell** | aliases from `aliases.sh`, a `k` wrapper (`k ns`, `k ctx`, otherwise kubectl), kubectl and Helm completion, bracketed paste, TERM fallback, Starship prompt |
| **Persistence** | named volumes for OpenCode, OpenTUI, uv, Neovim, and Kubernetes config; repo clones live in the workspace |

> [!NOTE]
> The upstream tools installed in the Dockerfile (`yq`, Glow, kubectl, Helm, OpenCode, Neovim, Starship, nvm, Node.js, and OpenSpec) are pinned with build args. Bun, Python, Go, and the other language runtimes come from Dev Container Features; pin those with feature options if your project needs exact versions. The resolved feature versions are stored in `devcontainer-lock.json`.

### Pinned build-time tools

| Tool | Version |
| --- | --- |
| [yq](https://github.com/mikefarah/yq) | `v4.54.3` |
| [Glow](https://github.com/charmbracelet/glow) | `v3.0.0` |
| [kubectl](https://kubernetes.io/docs/reference/kubectl/) | `v1.37.2` |
| [Helm](https://helm.sh) | `v4.3.1` |
| [OpenCode](https://opencode.ai) | `2.6.7` |
| [Neovim](https://neovim.io) | `v0.12.6` |
| [Starship](https://starship.rs) | `v1.27.0` |
| [nvm](https://github.com/nvm-sh/nvm) | `v0.41.0` |
| [Node.js](https://nodejs.org) | `26.13.1` |
| [OpenSpec](https://github.com/Fission-AI/OpenSpec) | `2.1.1` |

The pins and the upgrade procedure are in [Change tool versions](docs/configuration.md#change-tool-versions); pnpm is not preinstalled.

### Persistent volumes

Named volumes keep tool state and caches across container rebuilds:

| Volume | Container path | Purpose |
| --- | --- | --- |
| `opencode-share` | `~/.local/share/opencode` | OpenCode data |
| `opencode-state` | `~/.local/state/opencode` | OpenCode state |
| `opencode-config` | `~/.config/opencode` | OpenCode CLI and TUI settings (theme, session sidebar, tabs) |
| `opentui-cache` | `~/.local/share/opentui` | OpenTUI cache |
| `uv-cache` | `~/.local/share/uv` | uv package cache |
| `nvim-state` | `~/.local/state/nvim` | Neovim state |
| `nvim-share` | `~/.local/share/nvim` | Neovim plugins and data |
| `kubeconfig` | `~/.kube` | Kubernetes config and kind cluster contexts |

> [!WARNING]
> The volume names are global to the Docker daemon. Projects using this base share the same state and caches. Rename the `source=` values in `devcontainer.json` if you need per-project isolation. The `kubeconfig` volume contains cluster credentials; rename it per project if the clusters must be isolated.

The `opencode-config` volume holds the OpenCode CLI and TUI settings. A fresh volume starts empty. `post-create.sh` re-points the control-plane symlinks on every create and never overwrites a regular file a user left in the volume. To discard the persisted settings and rebuild the links, remove the container that mounts the volume, remove the volume, and recreate the container; stopping the container is not enough, because Docker refuses to remove a volume a container still references. The full procedure is in [Persisted OpenCode settings](docs/configuration.md#persisted-opencode-settings); the reset command is:

```bash
docker volume rm opencode-config
```

### Files

| Path | Purpose |
| --- | --- |
| `.devcontainer/Dockerfile` | Debian base, non-root user, locale, timezone default, and pinned CLI tools |
| `.devcontainer/devcontainer.json` | Features, mounts, environment, and lifecycle hooks |
| `.devcontainer/devcontainer-lock.json` | Resolved Dev Container Feature versions |
| `.devcontainer/post-create.sh` | Idempotent setup: timezone reconcile, host secret validation, env loading, ownership repair, shell hooks, helper symlinks, Helm login |
| `.devcontainer/host-init.sh` | Host-side init: create the overlay directories and the multi-repo workspace, and ignore `repos/` |
| `.devcontainer/examples/opencode/` | Example host MCP configuration and `research` agent override |
| `.devcontainer/bin/gh-app-token` | GitHub App installation token CLI: token, JSON, check, exec, and Git credential modes |
| `.devcontainer/bin/gh-app` | Wrapper that runs `gh` with a freshly minted installation token |
| `.devcontainer/bin/repo` | Multi-repo helper: clone, fork, list, switch, pr, worktree, and visibility |
| `.devcontainer/bin/drafting` | Drafting store helper: `init`, `use-local`, `status`, `path`, `ensure`, and `check` |
| `.devcontainer/bin/beads` | Beads ledger helper for the drafting store: `init`, `status`, `ready`, `sync`, `bootstrap`, `doctor`, and `issue` |
| `.devcontainer/drafting.example.json` | Tracked placeholder example for the drafting config |
| `.devcontainer/drafting.json` | Untracked mode 600 drafting config (git-ignored) |
| `.devcontainer/bin/git-safe-directory` | Git `safe.directory` helper: trusts `/workspace` with `--always` and keeps the conditional probe for other callers |
| `.devcontainer/aliases.sh` | Interactive shell aliases |
| `.devcontainer/starship.toml` | Starship prompt configuration |
| `opencode.jsonc` | OpenCode project config; minimal, defines no MCP servers, and loads no plugin |
| `.opencode/opencode.global.json` | Global control-plane config: default `orchestrator`, `AGENTS.md` instruction, worktree directory, and disabled `build` and `plan`; loads no plugin and denies `mcp.use *` and `plugin.use *` |
| `.opencode/AGENTS.md` | Control-plane instructions: TDD policy, OpenSpec workflow, worker rules, host overlay, and repository paths |
| `.opencode/agents/` | Eleven agent definitions: one primary `orchestrator` and ten subagents |
| `.opencode/agents/research.md` | Research subagent definition and write/network permissions |
| `.opencode/agents/copy-writer.md` | Copy writer subagent definition, skill routing, and prose and diagram permissions |
| `.opencode/skills/` | Role skills, `run-research`, the native process skills, and the vendored writing skills |
| `.opencode/skills/run-research/` | Research orchestration skill and report template |
| `.opencode/skills/technical-writer/` | Ten vendored technical-writer skills, MIT license, and upstream pin |
| `.opencode/skills/elements-of-style/` | Vendored Elements of Style reference and local wrapper |
| `.opencode/skills/diagramming-processes/` | Local Excalidraw-only diagramming skill, references, and templates |
| `.opencode/skills/writing-commits-and-pull-requests/` | Local skill for commit messages, pull request text, and review comments |
| `.opencode/skills/writing-readmes/` | Short user-first READMEs, landing order, and docs relocation |
| `.agents/skills/` | Six generated `openspec-*` skills: propose, explore, apply-change, update-change, sync-specs, and archive-change |
| `docs/configuration.md` | Tool versions, timezone, persisted OpenCode settings, drafting store, Beads ledger, host MCP, GitHub App tokens, and the research and copy-writer subagents |
| `docs/testing.md` | Smoke suite modes, the disposable test copy, and what each layer checks |
| `docs/troubleshooting.md` | Symptom-first fixes for Docker, timezone, `kind`, host secrets, Git, and the shell |
| `docs/migrations/2026-11-20-openspec.md` | OpenSpec adoption for an existing adopter checkout |
| `docs/migrations/2026-11-21-node-nvm.md` | Node.js, nvm, OpenSpec, and pnpm migration steps for an existing checkout |
| `docs/migrations/2026-12-07-drafting-store.md` | Rootless base migration: resolve the store root, set `store_path`, and route OpenSpec commands |
| `docs/diagrams/control-plane-workflow.png` | Rendered control-plane workflow diagram embedded in the README |
| `docs/diagrams/control-plane-workflow.excalidraw` | Editable Excalidraw source for the control-plane workflow diagram |
| `NOTICE` | Third-party writing skills and OpenSpec attribution |
| `scripts/render-excalidraw.sh` | Render `.excalidraw` sources to PNG beside them |
| `scripts/update-writing-skills.sh` | Refresh or verify the vendored writing skills |
| `research/` | Local research artifacts (gitignored) |
| `repos/` | Local multi-repo clones (gitignored, created by host-init) |
| `.drafting/` | Local drafting fallback store (gitignored, created by host-init) |
| `test/devcontainer-smoke.sh` | End-to-end smoke suite |
| `test/agents-smoke.sh` | Control-plane instructions and agent prompts |
| `test/skills-smoke.sh` | Native process skills and orchestration |
| `test/openspec-smoke.sh` | OpenSpec tree, generated skills, and the image-provided `openspec` version check |
| `test/openspec-workflow-smoke.sh` | Disposable-repo init, propose, validate, and archive flow |
| `test/docs-smoke.sh` | README, docs, NOTICE, and migration notes |
| `test/git-safe-directory-test.sh` | Conditional Git `safe.directory` fallback for the bind-mounted workspace |
| `test/paste-smoke.py` | PTY paste regression test |

`devcontainer.json` runs `post-create.sh` as the `postCreateCommand` and waits for it to finish before returning control.

### Everyday commands

```bash
drafting status
beads status
openspec status --change <name> --store <id>
bash test/devcontainer-smoke.sh static
repo worktree experiment feature/experiment
repo list
```

`drafting status` reports the configured store, its registration, and the layout. `beads status` prints the ledger from that store. `openspec status` reads one change through `--store`. The static test validates the configuration without building a container. `repo worktree` and `repo list` manage and inspect the workspace clones. See [Testing](docs/testing.md) for the full mode list. [Configuration](docs/configuration.md) covers the `drafting` and `beads` command tables and the `gh-app-token` and `gh-app` commands; the `repo` helper is under [Working with multiple repositories](#working-with-multiple-repositories).

## Troubleshooting

### kind fails with config.lock: permission denied

`kind` reports this when a workspace path is in `KUBECONFIG`. The cause and the fix are in [Troubleshooting](docs/troubleshooting.md#kind-fails-with-configlock-permission-denied).

## Where to go next

- [Configuration](docs/configuration.md): tool versions, timezone, [drafting repository](docs/configuration.md#drafting-repository), [Beads ledger](docs/configuration.md#beads-ledger), [GitHub App tokens](docs/configuration.md#github-app-tokens), and [host MCP and agent overrides](docs/configuration.md#host-mcp-and-agent-overrides).
- [Testing](docs/testing.md): the disposable copy, quick checks, the full suite, and every test mode.
- [Troubleshooting](docs/troubleshooting.md): symptom-first entries, including [kind fails with config.lock: permission denied](docs/troubleshooting.md#kind-fails-with-configlock-permission-denied).
- Migration notes: [OpenSpec](docs/migrations/2026-11-20-openspec.md), [Node.js and nvm](docs/migrations/2026-11-21-node-nvm.md), and [drafting store](docs/migrations/2026-12-07-drafting-store.md).
- [`.opencode/AGENTS.md`](.opencode/AGENTS.md): the control-plane policy that every agent loads.
- External references: [Dev Containers specification](https://containers.dev), [Dev Container Features](https://containers.dev/features), [Dev Containers CLI](https://github.com/devcontainers/cli), [Glow](https://github.com/charmbracelet/glow), [OpenCode](https://opencode.ai), and [Starship](https://starship.rs).
