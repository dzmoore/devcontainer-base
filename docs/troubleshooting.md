# Troubleshooting

Each entry names the symptom as it appears, then the cause and the fix. The [README quick start](../README.md#quick-start) covers the first container launch; the entries below assume a container that is already up.

## Docker is not available inside the container

The Docker-in-Docker feature needs a working Docker daemon on the host and a privileged container. Make sure Docker is running, then restart or rebuild the container. The smoke suite waits up to two minutes for the daemon to start.

## The time is UTC or the wrong timezone

Check the effective environment and system files inside the container:

```bash
date
echo "$TZ"
readlink -f /etc/localtime
cat /etc/timezone
```

If `TZ` is unset or the files report `Etc/UTC`, the container is older than the timezone change or was created without the image `ENV TZ`. Containers created before the change have no `ENV TZ` and still report `Etc/UTC`; running `post-create.sh` manually keeps UTC because the fallback reads `/etc/timezone`. Recreate the container instead:

```bash
devcontainer up --workspace-folder . --remove-existing-container
```

If you set `DEVCONTAINER_TZ` on the host, recreate the container so the value is applied; `echo "${DEVCONTAINER_TZ:-<unset>}"` shows the host value, and unset means US/Pacific. If you edit `containerEnv.TZ` in `devcontainer.json`, recreate the container after editing it; a restart does not apply `containerEnv`. If `post-create.sh` fails with `Invalid TZ`, fix the value to a real IANA zone file under `/usr/share/zoneinfo` and recreate. The validator resolves the target inside `/usr/share/zoneinfo` and requires the `TZif` magic header; it rejects unknown zones, non-zone entries such as `localtime`, `leapseconds`, and `posixrules`, directories, empty values, paths with `..`, multiline values, and paths that escape the zoneinfo tree.

This is a timezone problem, not a clock problem. The container uses the host/VM clock and cannot set it; `date -u` reflects that clock. If `date -u` itself is wrong, fix the Docker Desktop, WSL2, or colima VM clock instead.

## `kind` fails with `config.lock: permission denied`

This is a macOS VirtioFS issue: Kubernetes client-go locks every file listed in `KUBECONFIG`, and VirtioFS can create the lock file with mode `000`, so the next open fails. The default `KUBECONFIG` uses only the container-local `/home/developer/.kube/config`, which lives in the `kubeconfig` volume.

If you overrode `KUBECONFIG` to include a workspace path, remove it:

```bash
export KUBECONFIG=/home/developer/.kube/config
rm -f /workspace/.kube/config.lock
```

To merge a project kubeconfig into the container-local file, copy it to a temporary path on the container filesystem before flattening, so the VirtioFS path is never in `KUBECONFIG`:

```bash
cp /workspace/.kube/config /tmp/project-kubeconfig
KUBECONFIG="$HOME/.kube/config:/tmp/project-kubeconfig" kubectl config view --flatten > "$HOME/.kube/config.merged"
mv "$HOME/.kube/config.merged" "$HOME/.kube/config"
rm -f /tmp/project-kubeconfig
```

If you need a project config for read-only commands and are not using kind, you can set `KUBECONFIG=/workspace/.kube/config` explicitly; writes may still fail on macOS VirtioFS.

## Host secret mounts are empty or are directories

Create the GitHub directory and `.env` file on the host before the first launch (see [Optional: host secrets](../README.md#optional-host-secrets)). The GitHub source is a directory mount; if it is missing, add `.env` and `app.pem` and restart the container. The legacy `~/.devcontainer/brave/.env` file is no longer mounted; MCP hosts use `~/.devcontainer/opencode/secrets/brave_api_key`. Remove the old file after you confirm the overlay secret works.

## `gh-app-token` reports missing configuration

Create `~/.devcontainer/github/.env` with `GITHUB_APP_CLIENT_ID` (or `GITHUB_APP_ID`) and `GITHUB_APP_INSTALLATION_ID`, and put the private key at `~/.devcontainer/github/app.pem` (or set `GITHUB_APP_PRIVATE_KEY_FILE` to its in-container path). Recreate the container after changing the mount or host files. `gh-app-token check` verifies the setup end to end without printing the token.

## GitHub App token request fails

- HTTP 401: usually a wrong client ID or private key, clock skew, or an expired JWT. Check the App settings and the host clock, then retry.
- HTTP 404: the installation ID is wrong, or the App is not installed on that account. Copy the installation ID again from the App installation settings.
- HTTP 403: the App installation does not have the requested repository access or permission. Adjust the App installation or the `--repo`/`--permission` scope.
- `GITHUB_API_URL`/`GITHUB_SERVER_URL` errors: use HTTPS (except loopback test URLs) and a valid host and port. Set `GITHUB_API_VERSION` to match an older GitHub Enterprise Server instance, or leave it empty to omit the header.
- A malformed `.env` line reports the path and line number without echoing the value. Fix the line to `KEY=VALUE`.

## `git push` does not use the App token

Install the credential helper for the host you use. The helper only answers HTTPS requests for the configured host and port, and it returns no credentials for HTTP, a different host, or a different port. Check that the App has `Contents` access to the repository. If a user-level `credential.helper` such as `store`, `osxkeychain`, or `manager` is also configured, Git may persist the minted token after the helper returns it; remove or scope that helper for GitHub if that matters.

## `gh-app-token` uses old values after editing `.env`

Process environment variables win over the file. Interactive shells export `GITHUB_APP_*` from `.env`; run `reload` or open a new shell after editing it.

## Helm still uses the PAT

The post-create `ghcr.io` login is intentionally PAT-backed; installation tokens expire after about an hour. Keep a `GITHUB_TOKEN` with package access or log in manually when needed.

## The prompt shows boxes instead of icons

`starship.toml` uses Nerd Font glyphs. Install a [Nerd Font](https://www.nerdfonts.com/) and select it in your terminal.

## Permission errors on `.local`, `.config`, or `/workspace/repos`

Re-run the post-create script inside the container as the `developer` user:

```bash
bash .devcontainer/post-create.sh
```

It repairs ownership for `developer` and is safe to run repeatedly.

## `host-init.sh` warns about the `.drafting` fallback

`host-init.sh` prints a warning with the path, the observed mode and owner, and the fix when it cannot set mode 700 on `.drafting`. Run the printed command, replacing `<project>` with the directory the warning names:

```bash
sudo chown -R "$(id -un)" "<project>/.drafting" && chmod 700 "<project>/.drafting"
```

`host-init.sh` creates the fallback with mode 700 when no store is configured, and repairs an existing directory: it reads the mode first and runs `chmod 700` only when the mode differs. When `.devcontainer/drafting.json` is present, the fallback is inactive; `host-init.sh` prints a note and touches nothing. A symlink or a regular file at `.drafting` is never followed or replaced: `host-init.sh` prints a warning and leaves it alone.

## `git` fails with `detected dubious ownership` in `/workspace`

Git commands in `/workspace` fail with `fatal: detected dubious ownership in repository at '/workspace'`, while `stat` inside the container can still report the container UID for the same files. On a macOS or Colima host the bind mount carries the host UID, for example 501, and the container user is UID 1000. `devcontainer.json` sets `updateRemoteUserUID`, but the Dev Containers specification applies it on Linux hosts only.

`post-create.sh` calls `.devcontainer/bin/git-safe-directory --always /workspace`, so the global entry exists before any Git-dependent setup step. The `--always` mode skips the probe and adds the exact `/workspace` path unconditionally. Repeated runs leave one entry, existing entries survive, and a failed config write prints a warning without stopping setup. The entry trusts the `/workspace` repository only. It does not cover clones or worktrees under `/workspace/repos`, and it does not change file ownership.

The image also writes the system-level entry in `/etc/gitconfig`, with the same exact value and no wildcard, so root, cron, and `sudo` trust the path before `post-create.sh` runs. Without `--always`, the helper keeps its conditional mode for other callers: it adds the path only when `git -C <path> rev-parse --git-dir` prints the exact `detected dubious ownership` error.

The fixed-path trust is intentional. System-scope trust does let root git honor an untrusted tree's config, including `fsmonitor`, filters, and `sshCommand`, and run that tree's hooks, so run git there from a non-root shell.

Check both entries inside the container:

```bash
git config --global --get-all safe.directory
git config --system --get-all safe.directory
git -C /workspace status
```

A checkout too old to contain the `--always` call needs the trust before it can pull. Run the one-time bootstrap once, then rebuild so `post-create.sh` applies the entry:

```bash
git config --global --add safe.directory /workspace
devcontainer up --workspace-folder . --remove-existing-container
```

When a global write is not possible, `git -c safe.directory=/workspace -C /workspace pull` applies the trust to one command.

If Git reports the same error in a clone or worktree under `/workspace/repos`, run `.devcontainer/bin/git-safe-directory` with its path, for example `/workspace/repos/<owner>/<repo>`.

To match ownership instead of trusting the path, build with the host UID and the GID the container reports for the mount. `stat -c '%u:%g' /workspace` prints both values. In the observed macOS/Colima case they are `USER_UID=501` and `USER_GID=1000`:

```jsonc
"build": {
  "dockerfile": "Dockerfile",
  "args": { "USER_UID": "501", "USER_GID": "1000" }
}
```

`id -g` on the macOS host reports 20, the host group; set `USER_GID` to the GID the container sees.

## `--frozen-lockfile` fails

Run a normal `devcontainer build` or `devcontainer up` to refresh `.devcontainer/devcontainer-lock.json`, review the diff, and commit it. Prefer the CLI over hand edits; the only exception is the deterministic single-entry fallback below.

If CLI regeneration also churns unrelated feature entries, restore the previous lockfile and remove only the stale entry with a small JSON script, then validate with `--frozen-lockfile`. The diff must remove exactly one key and leave every other entry unchanged. For example, when removing `kubectl-helm-minikube`:

```bash
git checkout -- .devcontainer/devcontainer-lock.json
python3 - <<'PY'
import json, pathlib
p = pathlib.Path('.devcontainer/devcontainer-lock.json')
d = json.loads(p.read_text())
d['features'].pop('ghcr.io/devcontainers/features/kubectl-helm-minikube:1', None)
p.write_text(json.dumps(d, indent=2) + '\n')
PY
devcontainer build --workspace-folder . --frozen-lockfile
```

## Changing the `developer` user

The username appears in the Dockerfile default, `remoteUser`, the mounts, `remoteEnv.PATH`, and the smoke tests. Update all of them and run `test/devcontainer-smoke.sh static`.

The timezone default is a similar static contract: keep `ARG TZ=America/Los_Angeles` and the `${localEnv:DEVCONTAINER_TZ:America/Los_Angeles}` template default in `devcontainer.json` aligned with the static assertion in `test/devcontainer-smoke.sh`; the `pre` and runtime checks derive their expected zone from `ARG TZ` and `TZ`.

[Back to the README](../README.md).
