#!/usr/bin/env bash
# Focused test for the git safe.directory helper (conditional and `--always`).
#
# Git's GIT_TEST_ASSUME_DIFFERENT_OWNER=1 makes a repository look owned by a
# different user, so the exact "detected dubious ownership" path is exercised
# without sudo or a root-owned checkout. HOME and the global Git config live
# under /tmp/opencode, so the caller's real configuration is never read or
# written.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$REPO_ROOT/.devcontainer/bin/git-safe-directory"
POST_CREATE="$REPO_ROOT/.devcontainer/post-create.sh"
SMOKE="$REPO_ROOT/test/devcontainer-smoke.sh"
WORK_ROOT="/tmp/opencode/git-safe-directory-test-$$"

umask 077
export HOME="$WORK_ROOT/home"
export GIT_CONFIG_GLOBAL="$WORK_ROOT/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_TEST_ASSUME_DIFFERENT_OWNER

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

cleanup() { rm -rf -- "$WORK_ROOT"; }
trap cleanup EXIT
trap 'exit 130' INT TERM

rm -rf -- "$WORK_ROOT"
mkdir -p "$HOME" "$WORK_ROOT"

entries() { git config --global --get-all safe.directory 2>/dev/null || true; }
entry_count() { entries | grep -cxF -- "$1" || true; }
has_entry() { entries | grep -qxF -- "$1"; }

init_repo() {
  local dir="$1"
  mkdir -p -- "$dir"
  git init -q "$dir"
  git -C "$dir" config user.name "Git safe.directory test"
  git -C "$dir" config user.email "safe-directory@example.invalid"
}

# --- wiring ---------------------------------------------------------------
if [ -f "$HELPER" ]; then
  pass "helper exists at $HELPER"
else
  bad "helper exists at $HELPER"
fi
if [ -x "$HELPER" ]; then
  pass "helper is executable"
else
  bad "helper is executable"
fi

safe_section="$(
  awk '/^# --- git safe\.directory ---$/ { inside = 1; next }
       inside && /^# --- / { exit }
       inside { print }' "$POST_CREATE" 2>/dev/null || true
)"
if grep -qF -- '# --- git safe.directory ---' "$POST_CREATE"; then
  pass "post-create.sh has the git safe.directory marker"
else
  bad "post-create.sh has the git safe.directory marker"
fi
if printf '%s\n' "$safe_section" | grep -qF -- 'bin/git-safe-directory'; then
  pass "post-create.sh references the helper"
else
  bad "post-create.sh references the helper"
fi
if printf '%s\n' "$safe_section" | grep -qF -- '[ -x '; then
  pass "post-create.sh guards the helper call with an executable check"
else
  bad "post-create.sh guards the helper call with an executable check"
fi
if printf '%s\n' "$safe_section" | grep -qF -- '/workspace'; then
  pass "post-create.sh calls the helper for /workspace"
else
  bad "post-create.sh calls the helper for /workspace"
fi
if printf '%s\n' "$safe_section" | grep -qF -- '--always /workspace'; then
  pass "post-create.sh calls the helper with --always for /workspace"
else
  bad "post-create.sh calls the helper with --always for /workspace"
fi
safe_pos="$(grep -nF -- '# --- git safe.directory ---' "$POST_CREATE" 2>/dev/null | head -n1 | cut -d: -f1)"
chown_pos="$(grep -nF -- 'chown -R --no-dereference' "$POST_CREATE" 2>/dev/null | head -n1 | cut -d: -f1)"
workspace_pos="$(grep -nF -- '# --- multi-repo workspace ---' "$POST_CREATE" 2>/dev/null | head -n1 | cut -d: -f1)"
if [ -n "$safe_pos" ] && [ -n "$chown_pos" ] && [ -n "$workspace_pos" ] &&
  [ "$chown_pos" -lt "$safe_pos" ] && [ "$safe_pos" -lt "$workspace_pos" ]; then
  pass "post-create.sh runs safe.directory after ownership repair and before the workspace block"
else
  bad "post-create.sh runs safe.directory after ownership repair and before the workspace block"
fi
if grep -qF -- 'T1i Git safe.directory' "$SMOKE"; then
  pass "static suite runs the focused test as T1i Git safe.directory"
else
  bad "static suite runs the focused test as T1i Git safe.directory"
fi

if [ "$fail" -ne 0 ] || [ ! -x "$HELPER" ]; then
  echo "GIT SAFE.DIRECTORY TEST FAILED" >&2
  exit 1
fi

# --- normal repository is untouched --------------------------------------
repo="$WORK_ROOT/repo"
init_repo "$repo"
if "$HELPER" "$repo"; then
  pass "helper exits 0 for a normally owned repository"
else
  bad "helper exits 0 for a normally owned repository"
fi
if [ -z "$(entries)" ]; then
  pass "normally owned repository added no safe.directory entry"
else
  bad "normally owned repository added no safe.directory entry"
fi

# --- dubious ownership adds the exact path -------------------------------
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$HELPER" "$repo"; then
  pass "helper exits 0 on detected dubious ownership"
else
  bad "helper exits 0 on detected dubious ownership"
fi
if has_entry "$repo"; then
  pass "dubious ownership added the repository path"
else
  bad "dubious ownership added the repository path"
fi

# --- repeated runs stay idempotent ---------------------------------------
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$HELPER" "$repo"; then
  pass "repeated dubious-ownership run exits 0"
else
  bad "repeated dubious-ownership run exits 0"
fi
count="$(entry_count "$repo")"
if [ "$count" -eq 1 ]; then
  pass "repeated run keeps exactly one entry"
else
  bad "repeated run keeps exactly one entry (found $count)"
fi

# --- unrelated entries survive -------------------------------------------
unrelated="/opt/unrelated-safe-directory"
git config --global --add safe.directory "$unrelated"
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$HELPER" "$repo"; then
  pass "run with an existing entry exits 0"
else
  bad "run with an existing entry exits 0"
fi
if has_entry "$unrelated"; then
  pass "unrelated safe.directory entry survives"
else
  bad "unrelated safe.directory entry survives"
fi
count="$(entry_count "$repo")"
if [ "$count" -eq 1 ]; then
  pass "existing entry did not duplicate the repository path"
else
  bad "existing entry did not duplicate the repository path (found $count)"
fi

# --- non-repository and missing paths are no-ops -------------------------
plain="$WORK_ROOT/not-a-repository"
mkdir -p -- "$plain"
before="$(entries)"
if "$HELPER" "$plain"; then
  pass "helper exits 0 for a non-repository directory"
else
  bad "helper exits 0 for a non-repository directory"
fi
after="$(entries)"
if [ "$before" = "$after" ]; then
  pass "non-repository directory added nothing"
else
  bad "non-repository directory added nothing"
fi

missing="$WORK_ROOT/missing-directory"
before="$(entries)"
if "$HELPER" "$missing"; then
  pass "helper exits 0 for a missing path"
else
  bad "helper exits 0 for a missing path"
fi
after="$(entries)"
if [ "$before" = "$after" ]; then
  pass "missing path added nothing"
else
  bad "missing path added nothing"
fi

# --- paths containing spaces are preserved -------------------------------
space_repo="$WORK_ROOT/repository with spaces"
init_repo "$space_repo"
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$HELPER" "$space_repo"; then
  pass "helper exits 0 for a repository path with spaces"
else
  bad "helper exits 0 for a repository path with spaces"
fi
if has_entry "$space_repo"; then
  pass "repository path with spaces added exactly"
else
  bad "repository path with spaces added exactly"
fi
count="$(entry_count "$space_repo")"
if [ "$count" -eq 1 ]; then
  pass "repository path with spaces stored as one entry"
else
  bad "repository path with spaces stored as one entry (found $count)"
fi
if has_entry "$repo" && has_entry "$unrelated"; then
  pass "earlier entries survive adding a path with spaces"
else
  bad "earlier entries survive adding a path with spaces"
fi

# --- --always adds without probing for an ownership error ----------------
always_repo="$WORK_ROOT/always-repository"
init_repo "$always_repo"
if "$HELPER" --always "$always_repo" && has_entry "$always_repo"; then
  pass "--always adds the path without a dubious-ownership error"
else
  bad "--always adds the path without a dubious-ownership error"
fi

# --- repeated --always runs stay idempotent ------------------------------
if "$HELPER" --always "$always_repo"; then
  pass "repeated --always run exits 0"
else
  bad "repeated --always run exits 0"
fi
count="$(entry_count "$always_repo")"
if [ "$count" -eq 1 ]; then
  pass "repeated --always run keeps exactly one entry"
else
  bad "repeated --always run keeps exactly one entry (found $count)"
fi

# --- --always trusts a path that is not a repository ---------------------
plain_always="$WORK_ROOT/not-a-repository-always"
mkdir -p -- "$plain_always"
if "$HELPER" --always "$plain_always"; then
  pass "--always exits 0 for a non-repository directory"
else
  bad "--always exits 0 for a non-repository directory"
fi
if has_entry "$plain_always"; then
  pass "--always added the non-repository path"
else
  bad "--always added the non-repository path"
fi

# --- --always warns but exits 0 when the global config is unwritable -----
unwritable_parent="$WORK_ROOT/unwritable-parent"
: >"$unwritable_parent"
warn_out="$(GIT_CONFIG_GLOBAL="$unwritable_parent/config" \
  "$HELPER" --always "$always_repo" 2>&1 >/dev/null)" && warn_rc=0 || warn_rc=$?
if [ "$warn_rc" -eq 0 ]; then
  pass "--always exits 0 when the global config cannot be written"
else
  bad "--always exits 0 when the global config cannot be written (exit $warn_rc)"
fi
if printf '%s\n' "$warn_out" | grep -qF -- 'could not add'; then
  pass "--always warns when the global config cannot be written"
else
  bad "--always warns when the global config cannot be written (got '$warn_out')"
fi

# --- system scope keeps exactly the fixed path ---------------------------
system_config="$WORK_ROOT/system-gitconfig"
: >"$system_config"
if env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_SYSTEM="$system_config" \
  git config --system --add safe.directory /workspace; then
  pass "system scope accepts the image safe.directory entry"
else
  bad "system scope accepts the image safe.directory entry"
fi
if env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_SYSTEM="$system_config" \
  "$HELPER" --always /workspace; then
  pass "--always exits 0 with a system config present"
else
  bad "--always exits 0 with a system config present"
fi
system_entries="$(env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_SYSTEM="$system_config" \
  git config --system --get-all safe.directory 2>/dev/null || true)"
if [ "$system_entries" = "/workspace" ]; then
  pass "system safe.directory is exactly /workspace"
else
  bad "system safe.directory is exactly /workspace (got '$system_entries')"
fi
if env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_SYSTEM="$system_config" \
  git config --system --get-all safe.directory 2>/dev/null | grep -qF '*'; then
  bad "system safe.directory contains no wildcard"
else
  pass "system safe.directory contains no wildcard"
fi
count="$(entry_count /workspace)"
if [ "$count" -eq 1 ]; then
  pass "--always added /workspace exactly once at user scope"
else
  bad "--always added /workspace exactly once at user scope (found $count)"
fi

# --- a trailing slash is stored verbatim without duplicating the path ----
if "$HELPER" --always "$repo/"; then
  pass "--always exits 0 for a trailing-slash path"
else
  bad "--always exits 0 for a trailing-slash path"
fi
count="$(entry_count "$repo/")"
if [ "$count" -eq 1 ]; then
  pass "trailing-slash path stored verbatim once"
else
  bad "trailing-slash path stored verbatim once (found $count)"
fi
count="$(entry_count "$repo")"
if [ "$count" -eq 1 ]; then
  pass "trailing-slash run left the verbatim path unchanged"
else
  bad "trailing-slash run left the verbatim path unchanged (found $count)"
fi

# --- includeIf entries stay visible and do not defeat idempotency --------
include_work="$WORK_ROOT/include-work"
include_repo="$include_work/repo"
init_repo "$include_repo"
include_file="$WORK_ROOT/include-gitconfig"
git config --file "$include_file" --add safe.directory /opt/included-safe-directory
printf '[includeIf "gitdir:%s/"]\n\tpath = %s\n' "$include_work" "$include_file" \
  >>"$GIT_CONFIG_GLOBAL"
if ( cd "$include_repo" && "$HELPER" --always "$include_repo" ); then
  pass "--always exits 0 when the global config has an includeIf"
else
  bad "--always exits 0 when the global config has an includeIf"
fi
if ( cd "$include_repo" && "$HELPER" --always "$include_repo" ); then
  pass "repeated --always run with an includeIf exits 0"
else
  bad "repeated --always run with an includeIf exits 0"
fi
if ( cd "$include_repo" && git config --get-all safe.directory 2>/dev/null ) |
  grep -qxF -- '/opt/included-safe-directory'; then
  pass "includeIf safe.directory entry is still visible"
else
  bad "includeIf safe.directory entry is still visible"
fi
if git config --file "$include_file" --get-all safe.directory 2>/dev/null |
  grep -qxF -- '/opt/included-safe-directory'; then
  pass "includeIf safe.directory entry was not modified"
else
  bad "includeIf safe.directory entry was not modified"
fi
count="$(entry_count "$include_repo")"
if [ "$count" -eq 1 ]; then
  pass "includeIf run keeps exactly one entry"
else
  bad "includeIf run keeps exactly one entry (found $count)"
fi

if [ "$fail" -ne 0 ]; then
  echo "GIT SAFE.DIRECTORY TEST FAILED" >&2
  exit 1
fi
echo "GIT SAFE.DIRECTORY TEST PASSED"
