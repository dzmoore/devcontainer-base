#!/usr/bin/env bash
# Focused test for the conditional Git safe.directory fallback.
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

if [ "$fail" -ne 0 ]; then
  echo "GIT SAFE.DIRECTORY TEST FAILED" >&2
  exit 1
fi
echo "GIT SAFE.DIRECTORY TEST PASSED"
