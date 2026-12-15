#!/usr/bin/env bash
set -euo pipefail

GITHUB_ENV_FILE="$HOME/.dc/github/.env"
DEV_USER="${SUDO_USER:-$(id -un)}"

# --- timezone ---
# The image writes TZ from ARG TZ. A project can override it with containerEnv.TZ;
# reconcile /etc/localtime so clean-environment consumers (sudo -i, su -, cron,
# dockerd) see the same zone as normal processes.
if [ -z "${TZ+x}" ]; then
  TZ="$(cat /etc/timezone 2>/dev/null || true)"
fi
if [ -z "$TZ" ]; then
  echo "Invalid TZ: TZ is empty or unset, and /etc/timezone is empty or absent" >&2
  exit 1
fi
if [[ ! "$TZ" =~ ^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$ ]]; then
  echo "Invalid TZ '$TZ': expected an IANA zone such as America/Los_Angeles" >&2
  exit 1
fi
case "$TZ" in
  localtime|leapseconds|posixrules)
    echo "Invalid TZ '$TZ': not an IANA zone" >&2
    exit 1
    ;;
esac
zone="/usr/share/zoneinfo/$TZ"
if [ ! -f "$zone" ]; then
  echo "Invalid TZ '$TZ': $zone is not a zone file" >&2
  exit 1
fi
resolved="$(readlink -f -- "$zone" 2>/dev/null || true)"
case "$resolved" in
  /usr/share/zoneinfo/*) ;;
  *)
    echo "Invalid TZ '$TZ': $zone does not resolve inside /usr/share/zoneinfo" >&2
    exit 1
    ;;
esac
if ! head -c 4 "$resolved" | grep -q '^TZif'; then
  echo "Invalid TZ '$TZ': $resolved is not a TZif zone file" >&2
  exit 1
fi
export TZ
current="$(readlink -f /etc/localtime 2>/dev/null || true)"
if [ -z "$current" ] || [ "$current" != "$resolved" ]; then
  if [ -d /etc/localtime ]; then
    echo "Refusing to replace /etc/localtime: it is a directory" >&2
    exit 1
  fi
  sudo -n ln -sfn "$zone" /etc/localtime
fi
if [ "$(cat /etc/timezone 2>/dev/null || true)" != "$TZ" ]; then
  printf '%s\n' "$TZ" | sudo -n tee /etc/timezone >/dev/null
fi

# Read the GitHub token in a subshell so the rest of the script's child
# processes do not inherit it. The .bashrc block further down loads the env
# file for future interactive shells.
github_token=""
if [ -f "$GITHUB_ENV_FILE" ]; then
  echo "Loading GitHub env ($GITHUB_ENV_FILE)..."
  github_token="$(
    set -a
    . "$GITHUB_ENV_FILE"
    printf '%s' "${GITHUB_TOKEN:-}"
  )"
fi

echo "Configuring opencode directories..."
for dir in \
  "$HOME/.local/share/opencode" \
  "$HOME/.config/opencode" \
  "$HOME/.local/state/opencode" \
  "$HOME/.local/share/opentui/tree-sitter" \
  "$HOME/.local/share/uv" \
  "$HOME/.local/state/nvim" \
  "$HOME/.local/share/nvim" \
  "$HOME/.local/bin"; do
  sudo mkdir -p "$dir"
done

# Repair ownership for existing volumes. Fresh volumes inherit developer
# ownership from the pre-created directories in the Dockerfile. Chown the
# parent directories too so tools can create new files under them, including
# the per-user nvm tree that a narrower home chown can miss after a UID remap.
sudo chown -R --no-dereference "$DEV_USER:$DEV_USER" "$HOME/.nvm" "$HOME/.local" "$HOME/.config" "$HOME/.kube"

# --- git safe.directory ---
# updateRemoteUserUID only runs on Linux hosts, so a macOS/Colima bind mount can
# look owned by the host UID (for example 501) instead of the container user
# (1000). Git then refuses commands with "detected dubious ownership". Trust the
# exact /workspace path unconditionally, before any git-dependent setup step, so
# even a checkout too old to contain this fix can be pulled. This is a
# best-effort compatibility fallback, not an ownership fix; the image also writes
# the system-level entry. Without --always the helper keeps its conditional probe
# for other callers.
git_safe_directory="/workspace/.devcontainer/bin/git-safe-directory"
if [ -x "$git_safe_directory" ]; then
  "$git_safe_directory" --always /workspace
fi

# --- multi-repo workspace ---
# Clones live in the bind-mounted workspace so they persist without a named
# volume. /worktrees is a compatibility symlink.
echo "Configuring multi-repo workspace..."
mkdir -p /workspace/repos
if [ -L /worktrees ]; then
  if [ "$(readlink /worktrees)" != "/workspace/repos" ]; then
    sudo -n rm -f /worktrees
    sudo -n ln -s /workspace/repos /worktrees
  fi
elif mountpoint -q /worktrees 2>/dev/null; then
  echo "WARNING: /worktrees is an old volume mountpoint. Move its contents to" \
    "/workspace/repos, remove the worktrees volume from devcontainer.json, and" \
    "recreate the container. Then run 'git worktree repair' in each clone." >&2
elif [ -d /worktrees ]; then
  if [ -z "$(ls -A /worktrees 2>/dev/null)" ]; then
    sudo -n rmdir /worktrees
    sudo -n ln -s /workspace/repos /worktrees
  else
    echo "WARNING: /worktrees is a non-empty directory. Move its contents to" \
      "/workspace/repos and recreate the container. Then run 'git worktree repair'" \
      "in each clone; /worktrees was left untouched." >&2
  fi
else
  sudo -n ln -s /workspace/repos /worktrees
fi

# --- opencode host secrets ---
# The host overlay references secrets as {file:/etc/opencode/...}. Validate
# those references before OpenCode starts; never print the file contents.
while IFS= read -r secret; do
  if [ ! -f "$secret" ]; then
    echo "Missing host secret: $secret" >&2
    exit 1
  fi
  if [ ! -r "$secret" ]; then
    echo "Unreadable host secret: $secret" >&2
    exit 1
  fi
  if [ ! -s "$secret" ]; then
    echo "Empty host secret: $secret" >&2
    exit 1
  fi
done < <(
  find /etc/opencode -type f \( -name opencode.json -o -name opencode.jsonc \) -print0 2>/dev/null |
    xargs -0 -r grep -hoE '\{file:/etc/opencode/[^}]+\}' 2>/dev/null |
    sed -e 's/^{file://' -e 's/}$//' |
    sort -u
)

# --- opencode control plane ---
# ~/.config/opencode is a named volume. Re-point the control-plane symlinks on
# every create, but never overwrite a regular file or directory a user left in
# the persisted volume; warn with the reset path instead.
OC_SRC="/workspace/.opencode"
if [ -d "$OC_SRC" ]; then
  # Security F2: guard the persisted mount points before mkdir -p. A planted
  # symlink at agents/ or skills/ must never be followed (it would redirect the
  # links outside the volume or onto their own source), and a regular file must
  # not abort setup under set -e. Warn with the reset path and skip that
  # directory's installs instead.
  agents_mount_ok=1
  if [ -L "$HOME/.config/opencode/agents" ]; then
    echo "WARNING: ~/.config/opencode/agents is a symlink; refusing to follow it. Reset with: docker volume rm opencode-config" >&2
    agents_mount_ok=0
  elif [ -e "$HOME/.config/opencode/agents" ] && [ ! -d "$HOME/.config/opencode/agents" ]; then
    echo "WARNING: ~/.config/opencode/agents exists and is not a directory; leaving it untouched. Reset with: docker volume rm opencode-config" >&2
    agents_mount_ok=0
  fi
  skills_mount_ok=1
  if [ -L "$HOME/.config/opencode/skills" ]; then
    echo "WARNING: ~/.config/opencode/skills is a symlink; refusing to follow it. Reset with: docker volume rm opencode-config" >&2
    skills_mount_ok=0
  elif [ -e "$HOME/.config/opencode/skills" ] && [ ! -d "$HOME/.config/opencode/skills" ]; then
    echo "WARNING: ~/.config/opencode/skills exists and is not a directory; leaving it untouched. Reset with: docker volume rm opencode-config" >&2
    skills_mount_ok=0
  fi
  if [ "$agents_mount_ok" -eq 1 ]; then
    mkdir -p "$HOME/.config/opencode/agents"
  fi
  if [ "$skills_mount_ok" -eq 1 ]; then
    mkdir -p "$HOME/.config/opencode/skills"
  fi
  if [ ! -e "$HOME/.config/opencode/opencode.json" ] || [ -L "$HOME/.config/opencode/opencode.json" ]; then
    ln -sfn "$OC_SRC/opencode.global.json" "$HOME/.config/opencode/opencode.json"
  else
    echo "WARNING: ~/.config/opencode/opencode.json shadows the control-plane config; reset with: docker volume rm opencode-config" >&2
  fi
  if [ "$agents_mount_ok" -eq 1 ]; then
    for src in "$OC_SRC"/agents/*.md; do
      [ -e "$src" ] || continue
      dest="$HOME/.config/opencode/agents/$(basename "$src")"
      if [ ! -e "$dest" ] || [ -L "$dest" ]; then
        ln -sfn "$src" "$dest"
      else
        echo "WARNING: persisted agents/$(basename "$src") shadows the control-plane source; reset with: docker volume rm opencode-config" >&2
      fi
    done
  fi
  if [ "$skills_mount_ok" -eq 1 ]; then
    for src in "$OC_SRC"/skills/*; do
      [ -d "$src" ] || continue
      dest="$HOME/.config/opencode/skills/$(basename "$src")"
      if [ ! -e "$dest" ] || [ -L "$dest" ]; then
        ln -sfn "$src" "$dest"
      else
        echo "WARNING: persisted skills/$(basename "$src") shadows the control-plane source; reset with: docker volume rm opencode-config" >&2
      fi
    done
  fi
  # Remove stale links that point into the control plane but whose source is gone.
  if [ "$agents_mount_ok" -eq 1 ]; then
    for link in "$HOME/.config/opencode/agents"/*; do
      [ -L "$link" ] || continue
      case "$(readlink "$link")" in
        "$OC_SRC"/*)
          [ -e "$link" ] || rm -f "$link"
          ;;
      esac
    done
  fi
  if [ "$skills_mount_ok" -eq 1 ]; then
    for link in "$HOME/.config/opencode/skills"/*; do
      [ -L "$link" ] || continue
      case "$(readlink "$link")" in
        "$OC_SRC"/*)
          [ -e "$link" ] || rm -f "$link"
          ;;
      esac
    done
  fi
  # Security F3: enumerate the persisted volume entries the control plane does
  # not own. They are loaded from the volume and can shadow or extend the
  # control plane; a shadowing opencode.json disables the global policy denies.
  # Warn only: never delete user content.
  for sub in agents skills; do
    entry_dir="$HOME/.config/opencode/$sub"
    [ -d "$entry_dir" ] && [ ! -L "$entry_dir" ] || continue
    for entry in "$entry_dir"/*; do
      if [ ! -e "$entry" ] && [ ! -L "$entry" ]; then
        continue
      fi
      if [ -L "$entry" ]; then
        case "$(readlink "$entry")" in
          "$OC_SRC"/*) continue ;;
        esac
      fi
      name=${entry##*/}
      name=${name//[[:cntrl:]]/?}
      echo "WARNING: persisted $sub/$name is not a control-plane link; it was loaded from the opencode-config volume and may shadow or extend the control plane. A shadowing opencode.json disables the control-plane policy denies mcp.use * and plugin.use *; reset with: docker volume rm opencode-config" >&2
    done
  done
fi

echo "Installing GitHub App helper commands..."
for helper in gh-app-token gh-app; do
  src="/workspace/.devcontainer/bin/$helper"
  if [ -x "$src" ]; then
    ln -sfn "$src" "$HOME/.local/bin/$helper"
  fi
done
echo "Installing repo helper command..."
src="/workspace/.devcontainer/bin/repo"
if [ -x "$src" ]; then
  ln -sfn "$src" "$HOME/.local/bin/repo"
fi

echo "Installing drafting helper command..."
src="/workspace/.devcontainer/bin/drafting"
if [ -x "$src" ]; then
  ln -sfn "$src" "$HOME/.local/bin/drafting"
fi

echo "Installing beads helper command..."
src="/workspace/.devcontainer/bin/beads"
if [ -x "$src" ]; then
  ln -sfn "$src" "$HOME/.local/bin/beads"
fi

# host-init.sh creates the local drafting fallback as an empty directory. Never
# follow a symlink or replace a non-directory entry: either would change
# something outside the project or destroy user data. The symlink and
# non-directory guards run first in every mode, so a store-backed checkout with
# such an entry gets both the guard warning and the store-backed skip. A
# store-backed drafting config makes the fallback inactive, so the store guard
# precedes the repair. Otherwise repair an existing directory to mode 700. The
# repair is best-effort so a host-owned bind mount cannot abort container setup,
# and it skips chmod when the mode is already 700 because a different owner
# makes even a same-mode chmod fail. Do not create .drafting here; host-init.sh
# and `drafting use-local` own that.
if [ -L /workspace/.drafting ]; then
  echo "WARNING: /workspace/.drafting is a symlink; leaving it and its target untouched" >&2
elif [ -e /workspace/.drafting ] && [ ! -d /workspace/.drafting ]; then
  echo "WARNING: /workspace/.drafting exists and is not a directory; leaving it untouched" >&2
elif [ -f /workspace/.devcontainer/drafting.json ]; then
  # Store-backed drafting config: the .drafting fallback is inactive.
  :
elif [ -d /workspace/.drafting ]; then
  fallback_mode="$(stat -c '%a' -- /workspace/.drafting 2>/dev/null || true)"
  if [ "$fallback_mode" != "700" ]; then
    if ! chmod 700 -- /workspace/.drafting 2>/dev/null; then
      fallback_owner="$(stat -c '%U:%G' -- /workspace/.drafting 2>/dev/null || true)"
      echo "WARNING: could not set mode 700 on /workspace/.drafting (mode ${fallback_mode:-unknown}, owner ${fallback_owner:-unknown}); fix with: sudo chown -R \"$(id -un)\" /workspace/.drafting && chmod 700 /workspace/.drafting" >&2
    fi
  fi
fi

# --- openspec ---
# The CLI is installed from the standalone release in the Dockerfile, so it does
# not depend on Node and post-create does not install it. Verify the exact
# image-provided version and fail loudly on drift.
echo "Verifying OpenSpec..."
openspec_output="$(openspec --version 2>&1 || true)"
openspec_version="$(printf '%s\n' "$openspec_output" |
  grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)"
if [ "$openspec_version" != "2.1.1" ]; then
  echo "OpenSpec version mismatch: expected 2.1.1, got '$openspec_output'" >&2
  exit 1
fi
openspec --version

# OpenSpec enables anonymous telemetry by default. containerEnv sets
# OPENSPEC_TELEMETRY=0 and DO_NOT_TRACK=1 for every shell, and this persists the
# config key so the setting holds without the environment. Fail loudly if the
# pinned CLI ignores it.
echo "Disabling OpenSpec telemetry..."
openspec config set telemetry.enabled false
telemetry_enabled="$(openspec config get telemetry.enabled 2>/dev/null || true)"
if [ "$telemetry_enabled" != "false" ]; then
  echo "OpenSpec telemetry is still enabled (telemetry.enabled='$telemetry_enabled')" >&2
  exit 1
fi

# Kubernetes client-go locks every file listed in KUBECONFIG. On macOS
# VirtioFS bind mounts the lock file can be created with mode 000, which makes
# kind fail with "config.lock: permission denied". Keep the writable default
# kubeconfig on the container volume and do not include a workspace path in
# KUBECONFIG; merge a project-local config manually if needed.
echo "Configuring container-local kubeconfig..."
mkdir -p "$HOME/.kube"
chmod 700 "$HOME/.kube"
touch "$HOME/.kube/config"
chmod 600 "$HOME/.kube/config"
rm -f "$HOME/.kube/config.lock"

# VS Code's remote-containers integration injects a docker credential helper
# (credsStore) into ~/.docker/config.json that only works inside a live VS Code
# session. In other shells (agents, cron) the helper fails and poisons registry
# auth, so anonymous pulls of public images fail with "denied". Strip it so
# docker falls back to anonymous access for public registries.
DOCKER_CFG="$HOME/.docker/config.json"
if [ -f "$DOCKER_CFG" ] && yq -e '.credsStore' "$DOCKER_CFG" >/dev/null 2>&1; then
  yq -i 'del(.credsStore)' "$DOCKER_CFG"
  echo "Removed broken docker credsStore from $DOCKER_CFG"
fi

# yq is installed and pinned in the Dockerfile; verify it is available.
echo "Verifying yq..."
yq --version

if ! grep -qF '# --- github env ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<EOF

# --- github env ---
GITHUB_ENV_FILE="$GITHUB_ENV_FILE"
if [ -f "$GITHUB_ENV_FILE" ]; then
  set -a
  . "$GITHUB_ENV_FILE"
  set +a
fi
EOF
fi

echo "Logging into Helm registry with GitHub token..."
if [ -n "$github_token" ]; then
  printf '%s' "$github_token" | timeout 15 helm registry login ghcr.io -u unused --password-stdin 2>/dev/null || true
fi

echo "Setting up kubectl aliases and completion..."
if ! grep -qF '# --- kubectl aliases ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<'EOF'

# --- kubectl aliases ---
k() {
  case "$1" in
    ns) shift; kubens "$@" ;;
    ctx) shift; kubectx "$@" ;;
    *) kubectl "$@" ;;
  esac
}
if command -v kubectl >/dev/null 2>&1; then
  source <(kubectl completion bash 2>/dev/null)
  complete -F __start_kubectl k
fi
EOF
fi

echo "Setting up Helm completion..."
if ! grep -qF '# --- helm completion ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<'EOF'

# --- helm completion ---
if command -v helm >/dev/null 2>&1; then
  source <(helm completion bash 2>/dev/null)
fi
EOF
fi

echo "Verifying build-time tools..."
nvim --version >/dev/null
starship --version >/dev/null
glow --version >/dev/null
kubectl version --client >/dev/null
helm version --template '{{.Version}}' >/dev/null

if ! grep -qF '# --- devcontainer aliases ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<'EOF'

# --- devcontainer aliases ---
if [ -f /workspace/.devcontainer/aliases.sh ]; then
  . /workspace/.devcontainer/aliases.sh
fi
EOF
fi

if ! grep -qF '# --- terminal paste ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<'EOF'

# --- terminal paste ---
# Ghostty and some IDE terminals advertise a TERM whose terminfo entry is not
# present in the container (for example xterm-ghostty). Fall back to a known
# 256-color terminfo, and harden readline/flow control for reliable paste.
if [ -t 0 ] && [ -t 1 ]; then
  if [ -z "${TERM:-}" ] || [ "$TERM" = "dumb" ] || [ "$TERM" = "xterm" ] || ! infocmp "$TERM" >/dev/null 2>&1; then
    export TERM=xterm-256color
  fi
  stty -ixon 2>/dev/null || true
  bind 'set enable-bracketed-paste on' 2>/dev/null || true
fi
EOF
fi

if ! grep -qF '# --- starship prompt ---' "$HOME/.bashrc" 2>/dev/null; then
  cat >>"$HOME/.bashrc" <<'EOF'

# --- starship prompt ---
if command -v starship >/dev/null 2>&1; then
  eval "$(starship init bash)"
fi
EOF
fi

echo 'Dev container setup complete.'
