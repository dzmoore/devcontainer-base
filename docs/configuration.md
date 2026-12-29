# Configuration

This document is the reference for the configuration in `devcontainer-base`: tool versions, timezone, project-local paths, persisted OpenCode settings, the drafting store, the Beads ledger, host MCP overrides, GitHub App tokens, and the research and copy-writer subagents. The [README](../README.md) covers the quick start and how to use the base in a project. Every value here matches the current files, and each section names the owning file or test; where a static test pins the value, the section names the test to update in the same change.

## Change tool versions

Bump the relevant `ARG` at the top of `.devcontainer/Dockerfile`, then rebuild. For kubectl, Helm, and OpenSpec, update the matching per-architecture `SHA256` digest ARGs in the same change. For nvm, change `NVM_VERSION` and `NVM_INSTALL_SHA256` together. A Node.js bump changes only `NODE_VERSION` among the build args. Also update the pinned `26.13.1` literals in `test/devcontainer-smoke.sh` and `test/docs-smoke.sh`, and every `26.13.1` mention in the README. An OpenCode bump changes only `OPENCODE_VERSION` among the build args; `test/docs-smoke.sh` derives the version from that ARG and fails until the badge, the AI & workflow row, and the pinned-tools table match. The build runs `nvm alias default` and `nvm use default`, so `$NVM_DIR/current` follows the new version. `NVM_NO_SOURCE_FALLBACK=1` fails the build instead of compiling Node from source.

```bash
devcontainer build --workspace-folder .
```

`post-create.sh` stops with `OpenSpec version mismatch` unless the image binary reports exactly `2.1.1`. When you change `OPENSPEC_VERSION`, update the two `OPENSPEC_SHA256_*` ARGs and the expected version in `.devcontainer/post-create.sh` in the same change; `test/openspec-smoke.sh` asserts the same `2.1.1` literal. After a rebuild, check that `node --version` reports `26.13.1`, `nvm --version` reports `0.41.0`, and `openspec --version` reports `2.1.1`.

To change a Dev Container Feature or its options, edit `features` in `devcontainer.json` and run `devcontainer build` or `devcontainer up`. The CLI updates `devcontainer-lock.json` by default; commit the lockfile. Use `--frozen-lockfile` in CI to fail when the lockfile is out of date.

To rebuild an existing container after a change:

```bash
devcontainer up --workspace-folder . --remove-existing-container
```

OpenCode 2.6.x rejects Linux x64 CPUs missing `SSE4.2+POPCNT`. An OpenCode bump needs an image rebuild and a container recreate. Agent and skill config changes apply with `opencode reload` or a new session.

> [!NOTE]
> The runtime smoke test derives the expected yq, kubectl, and Helm versions from their `ARG`s in `.devcontainer/Dockerfile`, so the assertions stay in step with the pins automatically. It derives the expected timezone from the effective `TZ`. The `pre` mode runs before `post-create.sh` reconciles a `containerEnv` override; its `env: TZ` check compares against a literal `containerEnv.TZ` when one is set, and otherwise checks that `TZ` is non-empty for the `DEVCONTAINER_TZ` template. Its `/etc/localtime`, `/etc/timezone`, and offset checks compare against the image baseline from `ARG TZ`.

## Change the timezone

The image sets the system timezone to `America/Los_Angeles` (US/Pacific) from `ARG TZ` in `.devcontainer/Dockerfile`, and `ENV TZ` exposes it to processes. `US/Pacific` is a compatibility alias for the canonical `America/Los_Angeles` name.

`containerEnv.TZ` is set to `${localEnv:DEVCONTAINER_TZ:America/Los_Angeles}` in `devcontainer.json`: when `DEVCONTAINER_TZ` is unset, US/Pacific applies; when it is set, that zone wins. To change the zone without editing a tracked file, export it on the host and recreate:

```bash
DEVCONTAINER_TZ=Asia/Tokyo devcontainer up --workspace-folder . --remove-existing-container
```

Unset `DEVCONTAINER_TZ` to return to US/Pacific. Do not set it to an empty string; unset is the default. If you prefer a literal in the project file, replace the `TZ` template in the existing `containerEnv` object with a zone name, keeping `LANG` and `LC_ALL`:

```jsonc
"containerEnv": {
  "LANG": "en_US.UTF-8",
  "LC_ALL": "en_US.UTF-8",
  "TZ": "Asia/Tokyo",
  "STARSHIP_CONFIG": "/workspace/.devcontainer/starship.toml",
  "EDITOR": "nvim",
  "VISUAL": "nvim"
}
```

Use a real IANA zone file under `/usr/share/zoneinfo`. Non-zone entries such as `localtime`, `leapseconds`, and `posixrules` are rejected, as are directories, empty values, paths with `..`, and multiline values. The validator resolves the target inside `/usr/share/zoneinfo` and requires the `TZif` magic header, so a symlink that escapes the zoneinfo tree also fails. Use `DEVCONTAINER_TZ` or a literal IANA name; do not use the generic host `TZ`. Then recreate the container so `containerEnv` is applied:

```bash
devcontainer up --workspace-folder . --remove-existing-container
```

In VS Code, `${localEnv:...}` is resolved from the environment of the process that starts the dev container: launch VS Code from a shell with `DEVCONTAINER_TZ` exported, or use a literal in `devcontainer.json`. A GUI-launched VS Code may not see a shell-only export. Run **Dev Containers: Rebuild Container**; it re-creates the container, and the image build is normally a cache hit. A `containerEnv.TZ` change does not require an image change. For a CLI-only recreate without an image change, use the `devcontainer up --remove-existing-container` command above.

`post-create.sh` reconciles `/etc/localtime` and `/etc/timezone` from the effective `TZ`, so programs and clean-environment consumers agree with `date`. Invalid values (an unknown zone, a directory such as `America` or `Etc`, an empty value, or a path with `..`) fail with `Invalid TZ` instead of silently falling back to UTC.

> [!NOTE]
> To change the image default itself, edit `ARG TZ` in the Dockerfile and rebuild. `build.args.TZ` is not supported. The `DEVCONTAINER_TZ` template default and `ARG TZ` are part of the static test contract, so update the matching assertion in `test/devcontainer-smoke.sh` in the same change.

> [!IMPORTANT]
> Containers created before the timezone change have no `ENV TZ` and still have `/etc/timezone` set to `Etc/UTC`. Running `post-create.sh` manually keeps UTC because the fallback reads `/etc/timezone`; recreate the container to pick up the new image.

## Project-local configuration

The config keeps the writable Kubernetes config inside the container and leaves OpenCode's project settings in the workspace:

- `KUBECONFIG=/home/developer/.kube/config` - the container-local file lives in the `kubeconfig` volume and is where kind and kubectl write new contexts. It is intentionally the only default path: client-go locks every file in `KUBECONFIG`, and a workspace path on macOS VirtioFS can break `kind`. To use a project kubeconfig at `.kube/config`, merge or copy it manually; see [kind fails with `config.lock: permission denied`](troubleshooting.md#kind-fails-with-configlock-permission-denied).
- `opencode.jsonc` in the workspace root - OpenCode discovers project config automatically. This repository keeps it minimal: it defines no MCP servers and loads no plugin. Add project-specific OpenCode settings to `opencode.jsonc`.
- `STARSHIP_CONFIG=/workspace/.devcontainer/starship.toml` - the prompt config shipped with this base.

Change the `containerEnv` and `remoteEnv` values in `devcontainer.json` if your project uses different paths. The configuration also assumes the workspace is mounted at `/workspace`; if you change `workspaceFolder`, update the `/workspace` paths in `containerEnv`, `remoteEnv`, and the `.bashrc` hook in `post-create.sh`.

> [!WARNING]
> Kubeconfig files usually contain credentials. Do not commit `.kube/config` unless it is safe to share.

## Persisted OpenCode settings

`~/.config/opencode` is the `opencode-config` named volume. It keeps the OpenCode CLI and TUI settings in `cli.json`: the theme, the session sidebar state, and the open tabs. The settings survive a container rebuild because the volume outlives the container.

The volume is not seeded. A fresh volume starts empty, so the first launch has no saved settings. `post-create.sh` re-points the control-plane symlinks into the volume on every create: `opencode.json` links to `.opencode/opencode.global.json`, and each entry in `agents/` and `skills/` links to its source in `.opencode/`. It never overwrites a regular file or directory that a user left in the volume.

When a persisted file shadows a control-plane source, `post-create.sh` leaves the file in place and prints a warning with the reset path:

```text
WARNING: ~/.config/opencode/opencode.json shadows the control-plane config; reset with: docker volume rm opencode-config
```

To discard the persisted settings and let `post-create.sh` rebuild the links, remove the container that mounts the volume, remove the volume, and recreate the container. Stopping the container is not enough: Docker refuses to remove a volume that a stopped container still references.

```bash
docker rm -f $(docker ps -aq --filter volume=opencode-config) 2>/dev/null || true
docker volume rm opencode-config
devcontainer up --workspace-folder . --remove-existing-container
```

## Drafting repository

A drafting repository holds docs, specs, changes, issues, and ledger evidence for work that stays private. `.devcontainer/bin/drafting` resolves the source, reports the OpenSpec store that holds the drafts, and creates or repairs the local fallback. Its six commands are `init`, `use-local`, `status`, `path`, `ensure`, and `check`.

`devcontainer-base` is rootless: it has no local `openspec/` root or tracked `.openspec-store/` path. Its planning root is the store root that `drafting path --store-root` resolves, and its control-plane specs and changes live in its source store at `<drafting root>/stores/<store-id>/`. The base carries no `store:` line because it has no local OpenSpec config.

A drafting repository is a container of stores. Each source repository gets one OpenSpec store at `<drafting root>/stores/<store-id>/`: an `openspec/` root plus a committed `.openspec-store/store.yaml` with `version: 1` and the store ID. `store_path` in the untracked config selects the store directory under the drafting root, for example `stores/<store-id>`. An absent or `.` `store_path` keeps the drafting root itself as the store root, and a path that escapes the drafting root or traverses a symlink is refused. The machine registration that maps the ID to a path lives outside the repository, in the OpenSpec store registry, and is never committed. A fresh clone therefore carries the store metadata but no registration; `drafting status` reports it as unregistered and `drafting ensure` registers it.

Existing checkouts need the steps in [`docs/migrations/2026-12-07-drafting-store.md`](migrations/2026-12-07-drafting-store.md).

| Command | Purpose |
| --- | --- |
| `drafting init --repo <owner>/<name>` | Clone a private drafting repository, verify and register its store, and write the config |
| `drafting init --local <path>` | Register an existing local container; add `--store-path <rel>` to select a nested store root, or `--init-store` to create it |
| `drafting use-local` | Create and register the `.drafting/` fallback store, then write the config |
| `drafting status` | Report the source, mode, root, label, visibility, store ID, registration, doctor state, and layout; `--json` prints one object |
| `drafting path` | Print one layout path, the store root, or the store ID on stdout; warnings go to stderr |
| `drafting ensure` | Clone a missing remote, register or repair the store, and create the layout directories |
| `drafting check` | Print `OK`, `WARN`, and `FAIL` lines; `--strict` turns a warning into exit 1 and `--verify` rechecks remote visibility |

`drafting init` accepts `--store-path <rel>` to set `store_path` under the drafting root; the default is `.`, and the writers omit the key in that case. The tracked example is `.devcontainer/drafting.example.json`, which names `<owner>/<name>` and a placeholder store ID only. Copy it to `.devcontainer/drafting.json`, replace the placeholders, and run `chmod 600 .devcontainer/drafting.json`; the real file is untracked and git-ignored. `drafting init` and `drafting use-local` write that file themselves with mode 600.

### Store routing and lifecycle

`drafting path --store-root` prints the store root, the planning root for every change; it exits 4 when the root is missing, has no OpenSpec root, or has no readable store metadata. `drafting path --store` prints the store ID. `drafting path --docs`, `--specs`, `--changes`, `--issues`, and `--ledger` print the layout paths under the store root. These reads never clone, register, or create anything. Together they are the read-only seam that agents call instead of hardcoding a private path.

Drafting changes route through the store. Run `openspec new change <name> --store <id>`, then `openspec status --change <name> --store <id>`, `openspec validate <name> --store <id>`, and `openspec archive <name> --store <id>`. Read the ID from `drafting path --store` and pass it as `--store="$id"` so the ID stays one argument; the helper does not wrap the OpenSpec commands.

The store lifecycle commands are `openspec store setup <id> --path <path> --no-init-git` for a new store, `openspec store register <path> --id <id> --yes` for an existing root, and `openspec store doctor <id>` for health. `drafting ensure` runs the right one as needed.

### Remote, local, and fallback modes

`drafting init --repo <owner>/<name>` requires private visibility. It calls `repo visibility` before it clones and refuses a public or unknown repository with exit 3. It never silently creates a store root: a clone without a store root fails unless you pass `--init-store`. With the default `.` `store_path` the helper creates the OpenSpec root with `openspec init --tools none`; with a nested `store_path` it creates the store with `openspec store setup <id> --path <store root> --no-init-git`.

`drafting init --local <path>` takes an absolute existing directory that is not a symlink. Add `--store-path <rel>` to select the store root under that directory, and `--init-store` to create a missing store root. With the default `.` `store_path` it runs `openspec init --tools none`; with a nested `store_path` it runs `openspec store setup <id> --path <store root> --no-init-git`. The mode is labelled local-only, never private. `drafting use-local` creates `.drafting/` at the project root: mode 700, ignored by Git, and labelled local-only, unbacked, and unsynced.

When no source is configured, the helper uses `<project>/.drafting`. The helper derives the project root from its own resolved path, not the current directory, so `.drafting/` stays at the root of the checkout that owns the helper. `host-init.sh` creates the empty fallback directory with mode 700 and adds `.drafting/`, `.devcontainer/drafting.json`, and `.devcontainer/.drafting.lock` to the Git ignore rules. When `.devcontainer/drafting.json` is present, the fallback is inactive: `host-init.sh` prints a note and leaves `.drafting` untouched. `drafting use-local` and `drafting ensure` materialize the store; `drafting path` only reports it. The fallback is local-only, unbacked, and unsynced. `drafting path`, `drafting status`, `drafting use-local`, and `drafting ensure` write that warning to stderr; `drafting check` reports it as a `WARN` line.

`references: [<id>]` in the store's `openspec/config.yaml` is optional and read-only. It is a convenience for reading a store, not a requirement.

Stores are beta in OpenSpec 2.1.1, the version the base pins. The helper fails closed when `openspec` is missing or older than 2.1.1, or when the CLI lacks `openspec store list --json` and `openspec store doctor --json`.

The Beads ledger runs through `.devcontainer/bin/beads`. The image installs the pinned `bd` 1.3.4 binary; the helper runs it against the resolved drafting store, so the base checkout keeps no `.beads/` directory and no Dolt configuration. See [Beads ledger](#beads-ledger).

Public files carry no private repository name, token, or credential-bearing URL. Use `<owner>/<name>` placeholders in examples.

## Beads ledger

`.devcontainer/bin/beads` runs Beads (`bd`) against the resolved drafting store. `post-create.sh` symlinks it into `~/.local/bin` beside `drafting`.

| Command | Purpose |
| --- | --- |
| `beads init [--prefix <prefix>]` | Create `.beads/` in the store, disable metrics, verify the commit, the tracked set, and the ignored database, and print the store root and commit id |
| `beads status` | Print `bd list` from the store, with token and userinfo shapes redacted |
| `beads ready` | Print `bd ready` from the store, with the same redaction |
| `beads sync` | Push the Dolt ledger to the store origin |
| `beads bootstrap` | Restore the ledger in a fresh clone of the store |
| `beads doctor [--strict]` | Print `OK`, `WARN`, and `FAIL` lines for the version, store registration and health, tracked set, ignored database, hooks, and store ID; `--strict` turns a warning into exit 1 |
| `beads issue <verb>` | Read and write issues in the store: `create`, `list`, `show`, `update`, `close`, and `dep` |

`beads issue <create|list|show|update|close|dep>` forwards only a fixed set of flags. Issue bodies always travel on stdin through `--body-file -`, so a long body never lands on argv. Short texts, such as `--reason` and `--append-notes`, ride on argv because `bd` has no stdin form for them; `--append-notes` is single-valued, so the last value wins. The helper rejects `--db`, `--config`, and `--remote`, because the store is fixed by the sibling `drafting` helper.

The helper resolves the store with the checkout's own `drafting` helper, not the `drafting` found on `PATH`, and runs every `bd` command with the store root as the working directory. It accepts no path option. The store must be a separate Git worktree, not the base repository's worktree; the workspace clones under `repos/` qualify. If the store has an origin, it must differ from this repository's origin. The origin comparison covers the fetch and push URLs and normalizes ssh, https, scp, and local-path forms. A repository under the base checkout is refused unless it sits under the `repos/` workspace clone root. A store in the base repository's worktree, a store that shares the base origin, and the `.drafting` fallback all exit 3 before any `bd` store command. A Dolt push from any of them would publish the ledger to the public base remote.

`beads init` refuses a pre-existing `.beads/` directory and a dirty Git index, because `bd init` commits by default. It runs `bd init --skip-agents --skip-hooks`, then `bd metrics off`, and accepts the commit bd 1.3.4 makes: `.beads/config.yaml`, `.beads/metadata.json`, `.beads/.gitignore`, `.beads/README.md`, and the store-root `.gitignore`. The helper checks that commit, the tracked set, and the ignored `.beads/embeddeddolt/`, `.beads/dolt/`, and `.beads/proxieddb/` directories. It compares `core.hooksPath` before and after, prints the store root and commit id, and never amends or resets. A failure after the commit reports the partial state and the initialized ledger.

`beads status` and `beads ready` write nothing. `bd` may also write ignored runtime state, such as `.beads/.local_version`, during a read.

`beads sync` requires a store origin, refuses an origin that carries userinfo or a token, and requires the origin to equal `drafting.privateRemote` when that Git config key is set. It runs `bd dolt push` in the store, so invoking it from this checkout is safe. Dolt push is independent of Git hooks, and the helper does not verify Dolt authentication: a rejected push is reported as the `bd` error.

`beads bootstrap` restores a clone that is already configured as the drafting source. It takes no remote argument, because `bd` reads `sync.remote` from the committed configuration or detects `refs/dolt/data` on the origin.

`beads doctor` exits 4 when no store resolves, reports an uninitialized ledger as `WARN`, and prints the store ID with a relative or redacted path instead of the absolute private path.

The image installs `bd` 1.3.4 from the pinned release after a SHA-256 check. The helper requires `bd` in the range `>=1.3.4,<2.0`, parsed from the first `bd version` line, and never installs or upgrades it; a missing or out-of-range binary exits 1 with the required range.

`test/beads-smoke.sh` exercises the helper against a fake `bd`, which proves the helper contract only. The real-`bd` pilot (init, a blocked issue under `beads ready`, and sync plus bootstrap in a fresh clone) is a separate manual gate recorded in `tasks.md` under the store's change folder.

## OpenSpec telemetry

OpenSpec telemetry is disabled in this devcontainer. `.devcontainer/devcontainer.json` sets `OPENSPEC_TELEMETRY=0` and `DO_NOT_TRACK=1` in `containerEnv`. `.devcontainer/post-create.sh` runs `openspec config set telemetry.enabled false` after verifying the pinned CLI, so the opt-out holds even in shells without the environment variables. `post-create.sh` stops with `OpenSpec telemetry is still enabled` when the CLI keeps the setting on.

Outside this container, set either environment variable, or run:

```bash
openspec config set telemetry.enabled false
```

## Change an agent model

Every agent file in `.opencode/agents/` has its own `model:` line. The 11-agent control plane has an economical default tier and an intelligent sibling tier for `design` and `implementer`. `design` and `implementer` use `opencode-go/deepseek-v4.1-flash#max`. `design-intelligent` and `implementer-intelligent` use `opencode-go/kimi-k3.2-flash#max` for high-complexity or high-risk escalation. The `orchestrator` uses `opencode-go/glm-5.3-flash`. The other six subagents (`research`, `copy-writer`, `rubber-duck`, `task-enumerator`, `validator`, and `security-reviewer`) and the top-level `model` in `.opencode/opencode.global.json` stay `opencode-go/deepseek-v4.1-flash`.

Sibling pairs (`design` with `design-intelligent`, and `implementer` with `implementer-intelligent`) keep identical prompt bodies and ordered permissions. Only the model and the tier-identifying `description` may differ, and `test/devcontainer-smoke.sh` enforces the parity. The static suite checks the exact model string for every agent, so a model edit without the test edit fails `static`. A model change updates the agent file, `.opencode/AGENTS.md`, `README.md`, `docs/configuration.md`, and the matching static expectation in `test/devcontainer-smoke.sh` in the same change.

Apply the change to the running service:

```bash
opencode reload
```

### Design and implementation model tiers

The cost and performance figures in this section are dated 2026-12-28. They are user-provided and were not independently fetched or verified. They compare the economical tier (`opencode-go/deepseek-v4.1-flash#max`) with the intelligent tier (`opencode-go/kimi-k3.2-flash#max`).

| Metric | DeepSeek V4.1 Flash `#max` | Kimi K3.2 Flash `#max` |
| --- | --- | --- |
| Artificial Analysis score | 40 | 44 |
| Benchmark cost per task | ~$1.17 | ~$1.64 |
| Basic OpenCode Go monthly limit | $100 | $15 |

Benchmark cost per task is not subscription quota draw. The $15 Kimi monthly limit is 15% of the $100 DeepSeek monthly limit.

Per-million-token rates:

| Model | Input | Output | Cache read | Cache write |
| --- | --- | --- | --- | --- |
| DeepSeek V4.1 Flash `#max` | $0.15 | $0.60 | $0.003 | Not supplied |
| Kimi K3.2 Flash `#max` | $0.30 | $1.20 | $0.006 | $0.30 |

DeepSeek peak windows apply on weekdays 01:00-04:00 and 06:00-10:00 UTC. During those DeepSeek peak windows the per-million-token rates are $0.30 input, $1.20 output, and $0.006 cache read.

DeepSeek cache-write price was not supplied and is not invented.

Selection is governed by complexity/risk and the override, not the clock. An explicit economical-only user override restricts design and implementation dispatches to `design` and `implementer`.

## Host MCP and agent overrides

All MCP servers come from a host-owned overlay mounted read-only at
`/etc/opencode`. The project `opencode.jsonc` defines no MCP servers.
Host-only MCP is enforced by policy, not just convention: the global
control-plane config's top-level `policies` deny `mcp.use *` and `plugin.use *`,
the host overlay's top-level `policies` allow `mcp.use search-*` and any
non-search server it defines, and no plugin is allowlisted.
A clone can still add `opencode.json` or `.opencode/` agents and skills.
Project MCP servers and plugins are blocked by that policy, but clone agent
and skill definitions are trusted input: a cloned repository can shadow the
control-plane agents or skills, and `repo clone` warns when it finds them.
For an untrusted clone, pin the control-plane agents in the host overlay.
The `initializeCommand` hook runs `bash .devcontainer/host-init.sh` before the
container starts. The script creates `~/.devcontainer/opencode/` with `secrets/`,
`agents/`, and `skills/` subdirectories, sets mode `700` on the overlay and
`secrets/`, and never copies the examples or overwrites a file.

Create the overlay and the secret files on the host:

```bash
mkdir -p ~/.devcontainer/opencode/secrets
chmod 700 ~/.devcontainer/opencode ~/.devcontainer/opencode/secrets
printf '%s\n' "$BRAVE_API_KEY" > ~/.devcontainer/opencode/secrets/brave_api_key
chmod 600 ~/.devcontainer/opencode/secrets/brave_api_key
```

The canonical example is `.devcontainer/examples/opencode/opencode.json`. It
defines `search-parallel` (remote) and `search-brave` (local `npx`). Host search
servers use the `search-` name prefix, so the example allows `mcp.use search-*`
in one policy. Every new host search server must use the `search-` prefix. The
Brave server reads `BRAVE_API_KEY` from
`{file:/etc/opencode/secrets/brave_api_key}` and pins
`@brave/brave-search-mcp-server@2.1.5`. Hosts should pin and review every MCP
package they add; an unpinned `npx` package can change between starts. Copy the
example to `~/.devcontainer/opencode/opencode.json` and edit it for your host;
do not add MCP servers to a repository. The example agent override is
`.devcontainer/examples/opencode/agents/research.md`; copy it to
`~/.devcontainer/opencode/agents/research.md` to replace the research body while
inheriting the model and permissions.

If an existing host defines `parallel-search` or `brave-search-mcp-server`,
rename them to `search-parallel` and `search-brave`, then replace the per-server
`mcp.use` allows with one `mcp.use search-*` allow. If you keep a different
search server, give it a name that starts with `search-`. Alternatively, override
the research agent and its policies in the host overlay. A non-search server
still needs an explicit deny in every non-research agent.

`post-create.sh` validates every `{file:/etc/opencode/...}` reference in the
overlay before OpenCode starts. It fails with the exact path when a referenced
file is missing, unreadable, or empty. Do not print or log secret values.

> [!WARNING]
> The overlay is mounted read-only, which protects the host copy from accidental
> modification, not from disclosure. Any process running as `developer` in the
> container can read the overlay, and the container is privileged for
> Docker-in-Docker. Host configuration is trusted and can weaken project policy,
> so review it like code. A repository without the host overlay has no MCP
> servers, including no research MCP servers.

Docs-only and read-only agents must deny every host search or write-capable MCP
server. Host search servers use the `search-` name prefix, so every agent except
`research` denies `search-*`. Every non-search host MCP server needs a matching
deny in every non-research agent; append it to the host copy at
`~/.devcontainer/opencode/agents/<agent>.md` as well as the repository agent
files. Permission rules append to the base rules. `research` is the only agent
allowed to use the search MCP servers.

## GitHub App tokens

The `gh-app-token` helper mints short-lived GitHub App installation tokens on demand, so `gh`, `git`, and agents do not need a long-lived PAT in the container. It signs an RS256 JWT with the App private key and exchanges it at `POST /app/installations/<id>/access_tokens`. The App client secret is not used for this flow and should not be placed in the container.

The App must be installed on the target user or organization, with the repository access and permissions your commands need; an installation token cannot exceed them. Copy the installation ID from the App installation settings URL or from `GET /app/installations`.

Host files:

```text
~/.devcontainer/github/
  .env       # App ids plus optional GITHUB_TOKEN
  app.pem    # GitHub App private key
```

Example `.env`:

```dotenv
GITHUB_APP_CLIENT_ID=Iv1.example
GITHUB_APP_INSTALLATION_ID=12345678
# Optional (defaults shown):
# GITHUB_APP_PRIVATE_KEY_FILE=/home/developer/.dc/github/app.pem
# GITHUB_APP_ENV_FILE=/home/developer/.dc/github/.env
# GITHUB_API_URL=https://api.github.com
# GITHUB_SERVER_URL=https://github.com
# GITHUB_API_VERSION=2026-03-10
# Existing PAT fallback for Helm and other tools:
# GITHUB_TOKEN=ghp_example
```

`GITHUB_APP_CLIENT_ID` is preferred; `GITHUB_APP_ID` works as a fallback. The key path and env-file path are container paths. Both `GITHUB_API_URL` and `GITHUB_SERVER_URL` must use HTTPS, except for loopback test URLs. Set `GITHUB_API_VERSION` to match an older GitHub Enterprise Server instance, or leave it empty to omit the header.

`post-create.sh` symlinks both helpers into `~/.local/bin`, which is on the agent PATH:

```bash
gh-app-token                       # print a token
gh-app-token check                 # mint and summarize without printing the token
gh-app-token json                  # full API response, including expires_at
gh-app-token token --repo owner/repo --permission contents=write
gh-app-token exec -- gh pr list    # run one command with GH_TOKEN/GITHUB_TOKEN
gh-app pr list                     # wrapper around gh
```

`exec` sets `GH_HOST` and the matching `gh` variables: `GH_TOKEN`/`GITHUB_TOKEN` for `github.com`, `github.localhost`, and `*.ghe.com`; `GH_ENTERPRISE_TOKEN`/`GITHUB_ENTERPRISE_TOKEN` for other hosts. For a true GitHub Enterprise Server host, `gh` may infer a host from a repository remote, so run it in trusted repositories or verify the remote.

To let Git authenticate without exporting a token, install the credential helper for your host:

```bash
git config --global --replace-all credential.https://github.com.helper \
  '!/home/developer/.local/bin/gh-app-token git-credential'
```

For GitHub Enterprise Server, replace `github.com` with the server host and set `GITHUB_SERVER_URL`. The helper only answers HTTPS requests for the configured host and port.

Installation tokens expire after about one hour. The script mints on demand and does not cache them. The Helm `ghcr.io` login still uses `GITHUB_TOKEN` (or a manual login), because a one-hour installation token is not suitable for a persistent Helm registry login. A user-level Git credential store can still store or cache a token after the helper returns it (`store`, `osxkeychain`, and `manager` persist to disk; `cache` keeps it in memory); remove or scope such helpers for GitHub if that matters.

`token` and `json` output is sensitive. `gh-app` keeps the token in the child environment, and Git consumes the credential helper output directly.

The read-only mount protects the host copy from modification, not from container processes: any process running as `developer` in the container can read `app.pem` and mint tokens. Keep the App's permissions minimal and treat container access as App access.

Editing `.env` in a live interactive shell leaves the old exported values in that shell because process environment wins. Run `reload` or open a new shell after changing it.

## Research subagent

The control plane defines a `research` subagent and a `run-research` skill for evidence-backed web research. Search MCP servers come from the host overlay at `~/.devcontainer/opencode/opencode.json`, mounted read-only at `/etc/opencode`; the project `opencode.jsonc` defines no MCP servers. Host search servers use the `search-` name prefix, and the subagent uses the tools any of them expose as its primary and only search path; OpenCode's built-in `websearch` is disabled for the `research` agent.

Invoke the skill with a research question:

```text
@run-research find the best socket wrench that is recommended by community users and is affordable, and is available currently on amazon
```

The skill frames the question, launches several `research` subagents in parallel, runs an independent verification pass over the decision-driving claims, and writes a cited report. All artifacts go in one run folder:

```text
research/<YYYY-MM-DD>-<slug>/
├── brief.md
├── notes-community.md
├── notes-expert.md
├── notes-price-availability.md
├── notes-reliability.md
├── notes-alternatives.md   # optional fifth angle
├── verification.md
└── report.md
```

`research/` is gitignored; do not commit reports or evidence notes. The `research` subagent can write only under `research/**` and cannot use shell or Code Mode, launch subagents, or ask the user.

A `search-*` server that needs a key reads it from
`~/.devcontainer/opencode/secrets/`, and the secret file must be non-empty before
OpenCode starts; `post-create.sh` fails with the path when a
`{file:/etc/opencode/...}` reference is missing, unreadable, or empty. The Brave
example reads `~/.devcontainer/opencode/secrets/brave_api_key`. If one host MCP
server fails at runtime, the research agents continue with the others and record
the degraded mode. A repository without the host overlay has no research MCP
servers; the worker marks unsupported claims `unverified` rather than falling
back to built-in search. Amazon detail pages and Reddit may block fetching; the
report marks those claims `unverified` rather than inventing them.

## Copy writer subagent

The control plane defines a `copy-writer` subagent for finished prose and
Excalidraw diagrams: documentation, READMEs, design docs, ADRs, runbooks,
changelogs, postmortems, issue descriptions, API references, commit messages,
pull request descriptions and comments, release notes, error messages, and
other text a human will read, plus process, lifecycle, and interaction
diagrams. It loads the vendored writing skills by default and applies the house
rules: conclusion first, every claim traceable, one fact in one home, plain
English, and no em dashes or AI tells.

Ask the primary agent to use it:

```text
Use the copy-writer subagent to rewrite the README introduction for a platform team.
```

```text
Use the copy-writer subagent to write a commit message for the staged changes.
```

The agent writes prose and `.excalidraw` source files directly and returns
commit messages, pull request descriptions, and pull request comments as
ready-to-paste text. It does not commit, post, push, or open pull requests. It
can run a narrow set of read-only `git` and `gh` commands, plus
`scripts/render-excalidraw.sh` to render a diagram PNG. It cannot use the web,
launch subagents, or edit code and configuration.

OpenCode's path permissions do not resolve symlink targets. The orchestrator
resolves a delegated prose path with `readlink -f` and rejects symlinks or paths
outside the repository before dispatching `copy-writer`; clones are trusted for
prose paths.

### Vendored writing skills

| Skill | Source | Purpose |
| --- | --- | --- |
| `technical-writing` | technical-writer | Core house style, truth rules, and banned constructions |
| `writing-design-docs`, `recording-decisions`, `writing-changelogs`, `writing-runbooks`, `writing-issues`, `writing-postmortems` | technical-writer | Document-type formats |
| `documenting-contracts`, `documenting-legacy-codebases` | technical-writer | API and legacy documentation |
| `reviewing-technical-prose` | technical-writer | Final review pass |
| `writing-clearly-and-concisely` | the-elements-of-style | Strunk's 1918 rules and full reference |
| `diagramming-processes` | This repository, adapted from technical-writer and awesome-copilot | Excalidraw process and lifecycle diagrams, source plus PNG |
| `writing-commits-and-pull-requests` | This repository | Commit, pull request, and review-comment formats |
| `writing-readmes` | This repository, adapted from adewale/good-readme and luongnv89/skills | Short user-first READMEs, landing order, and docs relocation |

The technical-writer skills are vendored from
[riekelt/technical-writer](https://github.com/riekelt/technical-writer) at
commit `85e5372` (v1.8.4, MIT). The Elements of Style reference is vendored
from [obra/the-elements-of-style](https://github.com/obra/the-elements-of-style)
at commit `05fc4f0` (1918 text, public domain). The `diagramming-processes`
skill is local and adapted from technical-writer and
[github/awesome-copilot](https://github.com/github/awesome-copilot)'s
`excalidraw-diagram-generator` skill (MIT). `writing-commits-and-pull-requests`
is local to this repository.

`writing-readmes` is local and adapted from
[adewale/good-readme](https://github.com/adewale/good-readme) (MIT) and
[luongnv89/skills](https://github.com/luongnv89/skills) `readme-generator` (MIT).
The patterns are re-expressed in house style with no upstream text copied; see
`.opencode/skills/writing-readmes/UPSTREAM.md`.

At the pinned commit, the Elements of Style repository has no license file.
The 1918 text is public domain; the wrapper at
`.opencode/skills/elements-of-style/` is a local adaptation that points at the
verbatim text. See the `UPSTREAM.md` files for the exact pins and attribution.

### Diagrams

For process, lifecycle, and interaction diagrams, the skill writes an
`.excalidraw` source and renders a `.png` beside it with
`scripts/render-excalidraw.sh`. The `.excalidraw` file is the editable source;
the PNG is for Markdown. Commit both.

```bash
scripts/render-excalidraw.sh docs/diagrams/refund-process.excalidraw
```

The renderer uses the official `@excalidraw/cli` 0.3.0 through the headless
Firefox ESR installed in the devcontainer. It downloads the pinned CLI on first
use and uses the npm cache after that. Firefox ESR adds about 272 MB plus its
GTK and Mesa dependencies to the image; the CLI does not download a browser.
The `diagramming-processes` skill is not refreshed by
`scripts/update-writing-skills.sh`; it is repository-owned.

To refresh the vendored writing trees, run `scripts/update-writing-skills.sh`;
use `--check` to verify that the working tree matches the pinned commits. To
change a pin, edit the constants at the top of the script and update the
matching `UPSTREAM.md` and `NOTICE` in the same commit. The script needs
network access and is not part of the smoke suite.

## Design notes

A few choices are intentional and worth knowing before changing the setup:

- The non-root user uses `/bin/bash` because `nvm.sh` is bash-only and some Dev Container Features run `su <user> -c` snippets that rely on bash builtins.
- Firefox ESR is installed only for headless Excalidraw rendering. It is not a user-facing browser; it adds about 272 MB plus GTK and Mesa dependencies, and the official CLI drives it through Playwright's Firefox channel.
- `libatomic1` is required by the official Node.js arm64 binaries, and `ripgrep` avoids OpenCode's arm64 fallback path.
- Node.js `26.13.1` comes from nvm `v0.41.0`, installed in the image as `developer` under `/home/developer/.nvm`. The image PATH includes `/home/developer/.nvm/current/bin`, and `/etc/profile.d/00-nvm.sh`, `/etc/bash.bashrc`, and `/home/developer/.bashrc` expose Node and nvm to login and interactive shells. Each of those files sources `nvm.sh` with `--no-use`, so `.nvmrc` does not switch versions; run `nvm use` explicitly.
- `NVM_SYMLINK_CURRENT=true` keeps `$NVM_DIR/current` on the default Node version. The link is mutable: an interactive `nvm use` or `nvm install` repoints `node` for non-interactive consumers as well.
- `NVM_NO_SOURCE_FALLBACK=1` makes a failed Node binary download fail the build instead of falling back to a source compile.
- `make`, `gcc`, `g++`, and `libc6-dev` stay in the image so native npm addons build through npm's bundled `node-gyp`. An unconfigured `npm install` downloads Node headers from nodejs.org when it builds a native addon. For an offline or reproducible build, point node-gyp at the image headers, for example `npm_config_nodedir="$NVM_DIR/versions/node/v26.13.1" npm install` for the default version. After `nvm use`, pass that version's directory instead. The image does not set `npm_config_nodedir`.
- `post-create.sh` chowns `$HOME/.nvm` with the other runtime directories, so a container remapped to another UID can still run `npm install -g`.
- pnpm is not preinstalled. Run `npm install -g pnpm` to add it under the nvm global prefix.
- The nvm installer is checksum-pinned, and that checksum authenticates the installer text, not the nvm tree the installer clones. Node's tarball is verified by nvm against the same-origin `SHASUMS256.txt`. This is a narrower provenance claim than the pinned release digests for Glow, kubectl, Helm, and OpenSpec.
- OpenSpec `2.1.1` is installed from its standalone release, with the per-architecture SHA-256 verified before extraction. The binary is independent of the nvm-managed Node.js, so a Node.js upgrade does not change the CLI.
- A container created from an older image keeps the feature-based Node and the npm-installed OpenSpec until it is recreated.
- `less` is installed from Debian because Glow's `--pager` mode defaults to `less -r`, and `debian:bookworm-slim` does not include a pager.
- Mount targets are created and chowned in the image so fresh named volumes are writable by `developer`; `post-create.sh` repairs existing volumes.
- `post-create.sh` removes VS Code's `credsStore` from `~/.docker/config.json` so Docker registry auth does not fail outside a live VS Code session.
- The GitHub credential source is a read-only directory mount so `app.pem` can sit next to `.env`; the in-container `.env` path is unchanged. `gh-app-token` is dependency-free Python 3 plus the `openssl` CLI, and `post-create.sh` symlinks it and `gh-app` into `~/.local/bin`.
- The App client secret is not needed for installation tokens and is deliberately not mounted. The helper mints tokens on demand without caching; `check`, `exec`, and `git-credential` avoid printing tokens, while `token` and `json` are explicitly sensitive. Read-only protects the host copy, not confidentiality: any `developer` process can read `app.pem` and mint tokens, so keep App permissions minimal.
- The Helm `ghcr.io` login remains PAT-backed because installation tokens expire after about an hour.
- Terminal setup falls back to `xterm-256color` when the terminal's terminfo is missing, disables flow control (`stty -ixon`), and enables bracketed paste.
- kubectl and Helm are installed directly from official release artifacts instead of the `kubectl-helm-minikube` feature. The feature was removed because this setup does not need minikube, and direct installs allow exact pins and digest verification; the feature's Copilot customization is intentionally dropped.
- The Dockerfile records the official per-architecture SHA256 digests for the Glow, kubectl, Helm, and OpenSpec downloads next to their source URLs and verifies each download with `sha256sum --strict`. The repository, not a same-origin checksum, is the trust anchor for those tools; the nvm and Node.js installs use the narrower nvm check described above.
- Helm defaults to `v4.3.1`. To use Helm 3, change `HELM_VERSION` to `v3.22.1` and update the matching per-architecture digest ARGs; Helm 3 security support ends on 2027-02-10.
- Version support is policy-specific: kubectl `v1.37.2` supports Kubernetes 1.36-1.38, while Helm 4.3.x supports Kubernetes 1.34-1.37.
- Minikube is no longer included. `kind` remains the local-cluster option; re-add the feature or install minikube manually if a project needs it.
- Existing containers retain minikube and the other old feature binaries until they are recreated. `smoke-real` will fail the new minikube-absence assertions on those containers, and it expects `/etc/opencode` to be mounted and read-only because the runtime smoke asserts the overlay policy.
- The feature's `gnupg2`/`dirmngr` installs and its conditional `jq` install are intentionally gone. Add them explicitly if a project needs GPG verification or jq.
- `KUBECONFIG` points only at the container-local `/home/developer/.kube/config`. Kubernetes client-go locks every file listed in `KUBECONFIG`; on macOS VirtioFS bind mounts a lock file can be created with mode `000`, which breaks `kind`. The `kubeconfig` volume keeps this directory on the Docker volume filesystem and preserves contexts across rebuilds. `post-create.sh` creates the file, sets it to `0600`, and removes stale lock files. Do not add `/workspace/.kube/config` to the default `KUBECONFIG`; merge a project config manually instead.
- The `developer` username is part of the test contract. If you change it, update the Dockerfile default, `remoteUser`, mounts, `remoteEnv`, and smoke tests together, plus the `/home/developer/.nvm` paths and the nvm blocks in `/etc/profile.d/00-nvm.sh`, `/etc/bash.bashrc`, and `/home/developer/.bashrc`.
- The timezone precedence is the image baseline (`ARG TZ` → `ENV TZ`), then `containerEnv.TZ` (the `${localEnv:DEVCONTAINER_TZ:America/Los_Angeles}` template; an unset host variable means US/Pacific), then `post-create.sh`, which reconciles `/etc/localtime` and `/etc/timezone`. `TZ` is deliberately not set in `remoteEnv`, which affects only the Dev Containers tool and its terminal processes, not `docker exec`, daemons, or clean login shells, and it is not exported from `.bashrc`, which would make interactive and non-interactive environments disagree. Programs such as `sudo -i`, `su -`, cron, and dockerd may drop `TZ`, so they rely on `/etc/localtime`; post-create keeps that file and `/etc/timezone` in step with the effective zone.

[Back to the README](../README.md).
