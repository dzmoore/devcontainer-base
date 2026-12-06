#!/usr/bin/env bash
# Focused smoke test for the drafting helper skeleton, the local .drafting
# fallback, and the fallback ignore rules. Every case runs against a disposable
# project under /tmp/opencode with an isolated HOME and XDG roots, so it never
# touches the real worktree's .drafting directory.
set -euo pipefail

export OPENSPEC_TELEMETRY=0
export DO_NOT_TRACK=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
KEEP="${KEEP:-0}"

umask 077

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

roots=()
cleanup() {
  local root
  if [ "$KEEP" -eq 1 ]; then
    return 0
  fi
  for root in ${roots[@]+"${roots[@]}"}; do
    rm -rf -- "$root"
  done
}
trap cleanup EXIT

ROOT=""
PROJECT=""

# Create a fresh, isolated temp root and export an isolated HOME/XDG set.
new_isolated_root() {
  mkdir -p /tmp/opencode
  ROOT="$(mktemp -d /tmp/opencode/drafting-smoke.XXXXXX)"
  roots+=("$ROOT")
  export HOME="$ROOT/home"
  export XDG_CONFIG_HOME="$ROOT/config"
  export XDG_DATA_HOME="$ROOT/data"
  mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"
  if command -v openspec >/dev/null 2>&1; then
    openspec config set telemetry.enabled false >/dev/null 2>&1 || true
  fi
}

# Create a local bare remote fixture and a disposable copy of the helper.
make_project_fixture() {
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer/bin"
  git init -q --bare "$ROOT/remote.git"
  if [ -f "$REPO/.devcontainer/bin/drafting" ]; then
    install -m 700 "$REPO/.devcontainer/bin/drafting" \
      "$PROJECT/.devcontainer/bin/drafting"
  fi
}

# Run a command, capturing stdout, stderr, and the exit status in globals.
run_capture() {
  local out_file="$1" err_file="$2"
  shift 2
  set +e
  "$@" >"$out_file" 2>"$err_file"
  RUN_STATUS=$?
  set -e
  RUN_STDOUT="$(cat "$out_file")"
  RUN_STDERR="$(cat "$err_file")"
}

case_helper() {
  new_isolated_root
  make_project_fixture
  local helper="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$helper" ]; then
    bad "helper: .devcontainer/bin/drafting exists"
    return 0
  fi

  run_capture "$ROOT/help.out" "$ROOT/help.err" "$helper" --help
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "helper: --help exits 0"
  else
    bad "helper: --help exits 0 (got $RUN_STATUS)"
  fi
  local command
  for command in init use-local status path ensure check; do
    if printf '%s\n' "$RUN_STDOUT" |
      grep -Eq "(^|[[:space:]])$command([[:space:]]|$)"; then
      pass "helper: --help lists $command"
    else
      bad "helper: --help lists $command"
    fi
  done

  run_capture "$ROOT/none.out" "$ROOT/none.err" "$helper"
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "helper: no command exits 2"
  else
    bad "helper: no command exits 2 (got $RUN_STATUS)"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -q 'Usage:'; then
    pass "helper: no command prints usage to stderr"
  else
    bad "helper: no command prints usage to stderr"
  fi
  if [ -z "$RUN_STDOUT" ]; then
    pass "helper: no command writes nothing to stdout"
  else
    bad "helper: no command writes nothing to stdout"
  fi

  run_capture "$ROOT/unknown.out" "$ROOT/unknown.err" "$helper" bogus
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "helper: unknown command exits 2"
  else
    bad "helper: unknown command exits 2 (got $RUN_STATUS)"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -q 'Usage:'; then
    pass "helper: unknown command prints usage to stderr"
  else
    bad "helper: unknown command prints usage to stderr"
  fi
}

case_fallback_path() {
  new_isolated_root
  make_project_fixture
  local helper="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$helper" ]; then
    bad "fallback-path: .devcontainer/bin/drafting exists"
    return 0
  fi
  local fallback="$PROJECT/.drafting"

  # Absent fallback: exit 4 and create nothing.
  run_capture "$ROOT/absent.out" "$ROOT/absent.err" "$helper" path
  if [ "$RUN_STATUS" -eq 4 ]; then
    pass "fallback-path: absent root exits 4"
  else
    bad "fallback-path: absent root exits 4 (got $RUN_STATUS)"
  fi
  if [ -z "$RUN_STDOUT" ]; then
    pass "fallback-path: absent root writes nothing to stdout"
  else
    bad "fallback-path: absent root writes nothing to stdout"
  fi
  if [ ! -e "$fallback" ]; then
    pass "fallback-path: absent root is not created"
  else
    bad "fallback-path: absent root is not created"
  fi
  if [ ! -e "$PROJECT/.devcontainer/drafting.json" ]; then
    pass "fallback-path: absent root writes no config"
  else
    bad "fallback-path: absent root writes no config"
  fi

  # Present fallback: exact absolute path on stdout, warning on stderr.
  mkdir -p "$fallback"
  chmod 700 "$fallback"
  run_capture "$ROOT/present.out" "$ROOT/present.err" "$helper" path
  local expected
  expected="$(realpath -m -- "$fallback")"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "fallback-path: present root exits 0"
  else
    bad "fallback-path: present root exits 0 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "$expected" ]; then
    pass "fallback-path: present root prints exactly the absolute fallback path"
  else
    bad "fallback-path: present root prints exactly the absolute fallback path (got '$RUN_STDOUT', want '$expected')"
  fi
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "fallback-path: warning mentions $word"
    else
      bad "fallback-path: warning mentions $word"
    fi
  done
  if [ -z "$(find "$fallback" -mindepth 1 -print -quit)" ]; then
    pass "fallback-path: path does not materialize the fallback"
  else
    bad "fallback-path: path does not materialize the fallback"
  fi
  if [ ! -e "$PROJECT/.devcontainer/drafting.json" ]; then
    pass "fallback-path: path writes no config"
  else
    bad "fallback-path: path writes no config"
  fi

  # From a subdirectory the project root still comes from the helper path.
  mkdir -p "$PROJECT/sub/dir"
  run_capture "$ROOT/sub.out" "$ROOT/sub.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$PROJECT/sub/dir" "$helper" path
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "fallback-path: subdirectory invocation exits 0"
  else
    bad "fallback-path: subdirectory invocation exits 0 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "$expected" ]; then
    pass "fallback-path: subdirectory invocation prints the project-root fallback"
  else
    bad "fallback-path: subdirectory invocation prints the project-root fallback (got '$RUN_STDOUT', want '$expected')"
  fi
  if [ ! -e "$PROJECT/sub/dir/.drafting" ]; then
    pass "fallback-path: subdirectory invocation creates no subdirectory .drafting"
  else
    bad "fallback-path: subdirectory invocation creates no subdirectory .drafting"
  fi
}

case_fallback_ignore() {
  new_isolated_root
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer" "$PROJECT/sub"
  if [ ! -f "$REPO/.devcontainer/host-init.sh" ]; then
    bad "fallback-ignore: .devcontainer/host-init.sh exists"
    return 0
  fi
  if [ ! -f "$REPO/.gitignore" ]; then
    bad "fallback-ignore: .gitignore exists"
    return 0
  fi
  cp "$REPO/.devcontainer/host-init.sh" "$PROJECT/.devcontainer/host-init.sh"
  cp "$REPO/.gitignore" "$PROJECT/.gitignore"
  git init -q "$PROJECT"
  git init -q --bare "$ROOT/remote.git"
  git -C "$PROJECT" remote add origin "$ROOT/remote.git"

  # Run host-init twice, once from the project root and once from a
  # subdirectory, to prove path resolution and idempotency.
  run_capture "$ROOT/host-init-1.out" "$ROOT/host-init-1.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$PROJECT" bash .devcontainer/host-init.sh
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "fallback-ignore: host-init succeeds from the project root"
  else
    bad "fallback-ignore: host-init succeeds from the project root (got $RUN_STATUS)"
  fi
  run_capture "$ROOT/host-init-2.out" "$ROOT/host-init-2.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$PROJECT/sub" bash ../.devcontainer/host-init.sh
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "fallback-ignore: host-init succeeds from a subdirectory"
  else
    bad "fallback-ignore: host-init succeeds from a subdirectory (got $RUN_STATUS)"
  fi

  local fallback="$PROJECT/.drafting"
  if [ -d "$fallback" ]; then
    pass "fallback-ignore: host-init creates .drafting"
  else
    bad "fallback-ignore: host-init creates .drafting"
  fi
  if [ "$(stat -c '%a' "$fallback" 2>/dev/null || true)" = "700" ]; then
    pass "fallback-ignore: .drafting is mode 700"
  else
    bad "fallback-ignore: .drafting is mode 700 (got $(stat -c '%a' "$fallback" 2>/dev/null || true))"
  fi
  if [ -d "$fallback" ] &&
    [ -z "$(find "$fallback" -mindepth 1 -print -quit)" ]; then
    pass "fallback-ignore: .drafting is left empty for later materialization"
  else
    bad "fallback-ignore: .drafting is left empty for later materialization"
  fi

  local exclude_raw exclude_path pattern count
  exclude_raw="$(git -C "$PROJECT" rev-parse --git-path info/exclude)"
  case "$exclude_raw" in
    /*) exclude_path="$exclude_raw" ;;
    *) exclude_path="$PROJECT/$exclude_raw" ;;
  esac
  for pattern in \
    'repos/' \
    '.drafting/' \
    '.devcontainer/drafting.json' \
    '.devcontainer/.drafting.lock'; do
    if [ -f "$exclude_path" ]; then
      count="$(grep -cxF -- "$pattern" "$exclude_path" || true)"
    else
      count=0
    fi
    if [ "$count" -eq 1 ]; then
      pass "fallback-ignore: exclude has one '$pattern' entry after two runs"
    else
      bad "fallback-ignore: exclude has one '$pattern' entry after two runs (got $count)"
    fi
  done

  for pattern in \
    '/.drafting/' \
    '/.devcontainer/drafting.json' \
    '/.devcontainer/.drafting.lock'; do
    if [ -f "$PROJECT/.gitignore" ] &&
      grep -qxF -- "$pattern" "$PROJECT/.gitignore"; then
      pass "fallback-ignore: .gitignore carries '$pattern'"
    else
      bad "fallback-ignore: .gitignore carries '$pattern'"
    fi
  done

  # The ignore check must be anchored to the project root even when it runs
  # from a subdirectory.
  local ignored
  for ignored in .drafting .devcontainer/drafting.json .devcontainer/.drafting.lock; do
    if git -C "$PROJECT/sub" check-ignore -q -- "$PROJECT/$ignored"; then
      pass "fallback-ignore: '$ignored' is ignored from a subdirectory"
    else
      bad "fallback-ignore: '$ignored' is ignored from a subdirectory"
    fi
  done
}

if [ "$#" -eq 0 ]; then
  printf 'Usage: %s helper fallback-path fallback-ignore\n' \
    "$(basename -- "$0")" >&2
  exit 2
fi

for requested in "$@"; do
  case "$requested" in
    helper) case_helper ;;
    fallback-path) case_fallback_path ;;
    fallback-ignore) case_fallback_ignore ;;
    *)
      bad "unknown case '$requested'"
      ;;
  esac
done

if [ "$fail" -ne 0 ]; then
  echo "DRAFTING SMOKE FAILED" >&2
  exit 1
fi
echo "DRAFTING SMOKE PASSED"
