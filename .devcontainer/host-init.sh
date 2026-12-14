#!/usr/bin/env bash
# Host-side initialization for the Dev Container. Runs from initializeCommand
# before the container is created. It creates the host overlay directories and
# the multi-repo workspace, and never copies examples or overwrites files.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd "$script_dir/.." && pwd)"
HOST_CONFIG_DIR="${DEVCONTAINER_HOST_CONFIG_DIR:-$HOME/.devcontainer/opencode}"
example_dir="$project_root/.devcontainer/examples/opencode"

umask 077
mkdir -p "$HOST_CONFIG_DIR/secrets" "$HOST_CONFIG_DIR/agents" "$HOST_CONFIG_DIR/skills"
chmod 700 "$HOST_CONFIG_DIR" "$HOST_CONFIG_DIR/secrets"

# The local drafting fallback is an empty, private store root. A later
# `drafting use-local` or `drafting ensure` materializes the store; host-init
# only guarantees the directory exists with mode 700. A store-backed checkout
# (`.devcontainer/drafting.json`) makes the fallback inactive: it prints the
# note and never creates or repairs the entry. The symlink and non-directory
# guards run first in every mode so a store-backed checkout with such an entry
# gets both the guard warning and the note. Never follow a pre-existing symlink
# or replace a non-directory entry: either would touch something outside the
# project or destroy user data.
drafting_fallback="$project_root/.drafting"
store_backed=0
if [ -f "$project_root/.devcontainer/drafting.json" ]; then
  store_backed=1
  printf 'host-init: note: store-backed drafting config present; the .drafting fallback is inactive (local-only, unbacked, unsynced, unsupported for the Beads ledger)\n'
fi
if [ -L "$drafting_fallback" ]; then
  printf 'host-init: warning: %s is a symlink; leaving it untouched\n' \
    "$drafting_fallback" >&2
elif [ -e "$drafting_fallback" ] && [ ! -d "$drafting_fallback" ]; then
  printf 'host-init: warning: %s exists and is not a directory; leaving it untouched\n' \
    "$drafting_fallback" >&2
elif [ "$store_backed" -eq 1 ]; then
  : # The note above already covers the store-backed case; keep the entry as-is.
elif [ -d "$drafting_fallback" ]; then
  # Read the mode portably: GNU first, then BSD (no `--` on the BSD form).
  fallback_mode="$(stat -c '%a' -- "$drafting_fallback" 2>/dev/null ||
    stat -f '%Lp' "$drafting_fallback" 2>/dev/null || true)"
  if [ "$fallback_mode" != "700" ]; then
    if ! chmod 700 -- "$drafting_fallback" 2>/dev/null; then
      fallback_owner="$(stat -c '%U:%G' -- "$drafting_fallback" 2>/dev/null ||
        stat -f '%Su:%Sg' "$drafting_fallback" 2>/dev/null || true)"
      printf 'host-init: warning: could not set mode 700 on %s (mode %s, owner %s); fix with: sudo chown -R "%s" "%s" && chmod 700 "%s"\n' \
        "$drafting_fallback" "${fallback_mode:-unknown}" \
        "${fallback_owner:-unknown}" "$(id -un)" "$drafting_fallback" \
        "$drafting_fallback" >&2
    fi
  fi
else
  if ! mkdir -m 700 -- "$drafting_fallback"; then
    printf 'host-init: warning: could not create %s\n' \
      "$drafting_fallback" >&2
  fi
fi

umask 022
mkdir -p "$project_root/repos"

if git -C "$project_root" rev-parse --git-dir >/dev/null 2>&1; then
  exclude_path="$(git -C "$project_root" rev-parse --git-path info/exclude)"
  case "$exclude_path" in
    /*) ;;
    *) exclude_path="$project_root/$exclude_path" ;;
  esac
  mkdir -p "$(dirname "$exclude_path")"
  ensure_exclude() {
    local pattern="$1"
    if ! grep -qxF -- "$pattern" "$exclude_path" 2>/dev/null; then
      if [ -s "$exclude_path" ] && [ "$(tail -c 1 "$exclude_path" | wc -l)" -eq 0 ]; then
        printf '\n' >>"$exclude_path"
      fi
      printf '%s\n' "$pattern" >>"$exclude_path"
    fi
  }
  for pattern in \
    'repos/' \
    '.drafting/' \
    '.devcontainer/drafting.json' \
    '.devcontainer/.drafting.lock'; do
    ensure_exclude "$pattern"
  done
fi

printf 'Host config: %s\n' "$HOST_CONFIG_DIR"
printf 'Example: %s\n' "$example_dir"
