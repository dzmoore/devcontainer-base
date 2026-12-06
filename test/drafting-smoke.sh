#!/usr/bin/env bash
# Focused smoke test for the drafting helper skeleton, the local .drafting
# fallback, and the fallback ignore rules. Every case runs against a disposable
# project under /tmp/opencode with an isolated HOME and XDG roots, so it never
# touches the real worktree's .drafting directory. With no arguments every case
# runs; name cases to select them.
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

# Create a disposable Git project that carries the drafting ignore patterns and
# a copy of the helper. Config cases write ignored, mode-600 files under it.
make_config_fixture() {
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer/bin" "$PROJECT/.devcontainer/configs"
  HELPER="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$REPO/.devcontainer/bin/drafting" ]; then
    return 0
  fi
  install -m 700 "$REPO/.devcontainer/bin/drafting" "$HELPER"
  cat >"$PROJECT/.gitignore" <<'EOF'
/.drafting/
/.devcontainer/drafting.json
/.devcontainer/.drafting.lock
/.devcontainer/configs/
EOF
  git init -q "$PROJECT"
}

# Write a mode-600 config file from stdin.
write_config() {
  local path="$1"
  mkdir -p "$(dirname -- "$path")"
  cat >"$path"
  chmod 600 "$path"
}

# Write OpenSpec store metadata for a disposable remote clone.
write_store_metadata() {
  local root="$1" id="$2"
  mkdir -p "$root/.openspec-store"
  printf 'version: 1\nid: %s\n' "$id" >"$root/.openspec-store/store.yaml"
}

# Source the helper in a subshell, call resolve_drafting, and print the resolved
# globals as KEY=value lines. A nonzero resolve exit leaves stdout empty.
call_resolve() {
  run_capture "$ROOT/resolve.out" "$ROOT/resolve.err" \
    bash -c '
      source "$1"
      shift
      resolve_drafting "$@"
      printf "SOURCE=%s\nMODE=%s\nROOT=%s\nSTORE=%s\nOPENSPEC_ROOT=%s\nVISIBILITY=%s\nDOCS=%s\nSPECS=%s\nCHANGES=%s\nISSUES=%s\nLEDGER=%s\n" \
        "$D_SOURCE" "$D_MODE" "$D_ROOT" "$D_STORE" "$D_OPENSPEC_ROOT" \
        "$D_VISIBILITY" "$D_LAYOUT_DOCS" "$D_LAYOUT_SPECS" \
        "$D_LAYOUT_CHANGES" "$D_LAYOUT_ISSUES" "$D_LAYOUT_LEDGER"
    ' _ "$HELPER" "$@"
}

resolve_field() {
  printf '%s\n' "$RUN_STDOUT" | sed -n "s/^$1=//p"
}

assert_resolve_status() {
  local label="$1" want="$2"
  if [ "$RUN_STATUS" -eq "$want" ]; then
    pass "$label: exit $want"
  else
    bad "$label: exit $want (got $RUN_STATUS)"
  fi
  if [ "$want" -eq 0 ]; then
    return 0
  fi
  if [ -z "$RUN_STDOUT" ]; then
    pass "$label: writes nothing to stdout"
  else
    bad "$label: writes nothing to stdout (got '$RUN_STDOUT')"
  fi
}

assert_resolve_field() {
  local label="$1" field="$2" want="$3" got
  got="$(resolve_field "$field")"
  if [ "$got" = "$want" ]; then
    pass "$label: $field=$want"
  else
    bad "$label: $field=$want (got '$got')"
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

case_store_capability() {
  new_isolated_root
  make_project_fixture
  local helper="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$helper" ]; then
    bad "store-capability: .devcontainer/bin/drafting exists"
    return 0
  fi

  # The real 2.1.1 CLI passes the check; path then reports the absent root.
  run_capture "$ROOT/real.out" "$ROOT/real.err" "$helper" path
  if [ "$RUN_STATUS" -eq 4 ]; then
    pass "store-capability: real openspec passes the capability check"
  else
    bad "store-capability: real openspec passes the capability check (got $RUN_STATUS)"
  fi

  # A CLI that is not on PATH fails closed with a 2.1.1 message.
  local minbin="$ROOT/minbin"
  mkdir -p "$minbin"
  ln -s "$(command -v bash)" "$minbin/bash"
  ln -s "$(command -v readlink)" "$minbin/readlink"
  ln -s "$(command -v dirname)" "$minbin/dirname"
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" \
    env PATH="$minbin" "$helper" path
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "store-capability: missing openspec exits 1"
  else
    bad "store-capability: missing openspec exits 1 (got $RUN_STATUS)"
  fi
  if grep -q '2\.1\.1' "$ROOT/missing.err"; then
    pass "store-capability: missing openspec names 2.1.1"
  else
    bad "store-capability: missing openspec names 2.1.1"
  fi

  # A 2.1.0 CLI fails closed with a 2.1.1 message.
  local oldbin="$ROOT/oldbin"
  mkdir -p "$oldbin"
  cat >"$oldbin/openspec" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf '2.1.0\n'
  exit 0
fi
exit 1
EOF
  chmod +x "$oldbin/openspec"
  run_capture "$ROOT/old.out" "$ROOT/old.err" \
    env PATH="$oldbin:$PATH" "$helper" path
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "store-capability: openspec 2.1.0 exits 1"
  else
    bad "store-capability: openspec 2.1.0 exits 1 (got $RUN_STATUS)"
  fi
  if grep -q '2\.1\.1' "$ROOT/old.err"; then
    pass "store-capability: openspec 2.1.0 names 2.1.1"
  else
    bad "store-capability: openspec 2.1.0 names 2.1.1"
  fi

  # A 2.1.1 CLI without the store commands fails closed the same way.
  local nostorebin="$ROOT/nostorebin"
  mkdir -p "$nostorebin"
  cat >"$nostorebin/openspec" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf '2.1.1\n'
  exit 0
fi
exit 1
EOF
  chmod +x "$nostorebin/openspec"
  run_capture "$ROOT/nostore.out" "$ROOT/nostore.err" \
    env PATH="$nostorebin:$PATH" "$helper" path
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "store-capability: 2.1.1 without store commands exits 1"
  else
    bad "store-capability: 2.1.1 without store commands exits 1 (got $RUN_STATUS)"
  fi
  if grep -q '2\.1\.1' "$ROOT/nostore.err"; then
    pass "store-capability: 2.1.1 without store commands names 2.1.1"
  else
    bad "store-capability: 2.1.1 without store commands names 2.1.1"
  fi
}

case_store_registry() {
  new_isolated_root
  make_project_fixture
  local helper="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$helper" ]; then
    bad "store-registry: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "store-registry: openspec is installed"
    return 0
  fi

  # Wrap openspec so every invocation is recorded with argument boundaries.
  local shim="$ROOT/shim"
  mkdir -p "$shim"
  cat >"$shim/openspec" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do printf '<%s>' "\$arg"; done >>"$ROOT/openspec.log"
printf '\n' >>"$ROOT/openspec.log"
exec "$real_openspec" "\$@"
EOF
  chmod +x "$shim/openspec"
  export PATH="$shim:$PATH"
  export OPENSPEC_LOG="$ROOT/openspec.log"

  # Call a sourced helper function in a subprocess; the helper must not run main.
  helper_call() {
    run_capture "$ROOT/call.out" "$ROOT/call.err" \
      bash -c 'source "$1"; shift; "$@"' _ "$helper" "$@"
  }

  local id="reg-id"
  local store_path="$ROOT/store path"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup "$id" --path "$store_path" \
    --no-init-git --json
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: fixture store is created at a path with spaces"
  else
    bad "store-registry: fixture store is created at a path with spaces (got $RUN_STATUS)"
  fi

  # Valid IDs pass; every unsafe shape exits 2 before any CLI call.
  helper_call validate_store_id "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: valid store ID is accepted"
  else
    bad "store-registry: valid store ID is accepted (got $RUN_STATUS)"
  fi
  : >"$OPENSPEC_LOG"
  local unsafe
  while IFS= read -r unsafe; do
    helper_call validate_store_id "$unsafe"
    if [ "$RUN_STATUS" -eq 2 ]; then
      pass "store-registry: unsafe ID '$unsafe' is rejected with 2"
    else
      bad "store-registry: unsafe ID '$unsafe' is rejected with 2 (got $RUN_STATUS)"
    fi
  done <<'UNSAFE'
has space
semi;colon
-leading-dash
slash/id
..
UNSAFE
  helper_call validate_store_id ""
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "store-registry: empty store ID is rejected with 2"
  else
    bad "store-registry: empty store ID is rejected with 2 (got $RUN_STATUS)"
  fi
  if [ ! -s "$OPENSPEC_LOG" ]; then
    pass "store-registry: unsafe IDs never invoke openspec"
  else
    bad "store-registry: unsafe IDs never invoke openspec"
  fi

  # Registration refuses unsafe IDs without touching the CLI.
  local unsafe_again
  while IFS= read -r unsafe_again; do
    helper_call register_store_path "$unsafe_again" "$store_path"
    if [ "$RUN_STATUS" -eq 2 ]; then
      pass "store-registry: registering unsafe ID '$unsafe_again' exits 2"
    else
      bad "store-registry: registering unsafe ID '$unsafe_again' exits 2 (got $RUN_STATUS)"
    fi
  done <<'UNSAFE'
has space
semi;colon
-leading-dash
UNSAFE
  if [ ! -s "$OPENSPEC_LOG" ]; then
    pass "store-registry: unsafe registration never invokes openspec"
  else
    bad "store-registry: unsafe registration never invokes openspec"
  fi

  # Metadata extraction reads the store file without sourcing it.
  helper_call store_metadata_id "$store_path"
  if [ "$RUN_STATUS" -eq 0 ] && [ "$RUN_STDOUT" = "$id" ]; then
    pass "store-registry: metadata extraction prints the store ID"
  else
    bad "store-registry: metadata extraction prints the store ID (got '$RUN_STDOUT', status $RUN_STATUS)"
  fi
  local bad_meta="$ROOT/bad-meta"
  mkdir -p "$bad_meta/.openspec-store"
  printf 'version: 1\nid: bad id\n' >"$bad_meta/.openspec-store/store.yaml"
  helper_call store_metadata_id "$bad_meta"
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "store-registry: invalid metadata ID exits 2"
  else
    bad "store-registry: invalid metadata ID exits 2 (got $RUN_STATUS)"
  fi

  helper_call store_is_registered "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: registered store is detected"
  else
    bad "store-registry: registered store is detected (got $RUN_STATUS)"
  fi
  helper_call store_is_healthy "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: healthy store is detected"
  else
    bad "store-registry: healthy store is detected (got $RUN_STATUS)"
  fi

  # An unregistered but healthy root: healthy, not registered.
  run_capture "$ROOT/unregister.out" "$ROOT/unregister.err" \
    "$real_openspec" store unregister "$id" --json
  helper_call store_is_registered "$id"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "store-registry: unregistered store is reported unregistered"
  else
    bad "store-registry: unregistered store is reported unregistered (got $RUN_STATUS)"
  fi
  helper_call store_is_healthy "$id"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "store-registry: unregistered store is not reported healthy"
  else
    bad "store-registry: unregistered store is not reported healthy (got $RUN_STATUS)"
  fi

  # The registration helper quotes the path with spaces as a single argument.
  : >"$OPENSPEC_LOG"
  helper_call register_store_path "$id" "$store_path"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: registration helper registers the store"
  else
    bad "store-registry: registration helper registers the store (got $RUN_STATUS)"
  fi
  if grep -qxF "<store><register><$store_path><--id><$id><--yes><--json>" \
    "$OPENSPEC_LOG"; then
    pass "store-registry: path with spaces reaches openspec as one argument"
  else
    bad "store-registry: path with spaces reaches openspec as one argument"
  fi
  helper_call store_is_registered "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: registration helper makes the store registered"
  else
    bad "store-registry: registration helper makes the store registered (got $RUN_STATUS)"
  fi

  # Duplicate detection compares the registered root with the expected root.
  local other="$ROOT/other store"
  mkdir -p "$other"
  helper_call store_duplicate_id "$id" "$other"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: duplicate ID at another path is detected"
  else
    bad "store-registry: duplicate ID at another path is detected (got $RUN_STATUS)"
  fi
  helper_call store_duplicate_id "$id" "$store_path"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "store-registry: same path is not a duplicate"
  else
    bad "store-registry: same path is not a duplicate (got $RUN_STATUS)"
  fi

  # A deleted root leaves a stale registration that doctor reports unhealthy.
  rm -rf "$store_path"
  helper_call store_is_stale "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: stale registry entry is detected"
  else
    bad "store-registry: stale registry entry is detected (got $RUN_STATUS)"
  fi
  helper_call store_is_registered "$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: stale registration still lists the ID"
  else
    bad "store-registry: stale registration still lists the ID (got $RUN_STATUS)"
  fi
  run_capture "$ROOT/doctor-stale.out" "$ROOT/doctor-stale.err" \
    "$real_openspec" store doctor "$id" --json
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-registry: stale doctor exits 0 (health must come from JSON)"
  else
    bad "store-registry: stale doctor exits 0 (got $RUN_STATUS)"
  fi
  helper_call store_is_healthy "$id"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "store-registry: stale store is not reported healthy"
  else
    bad "store-registry: stale store is not reported healthy (got $RUN_STATUS)"
  fi
}

case_store_routing() {
  new_isolated_root
  make_project_fixture
  local helper="$PROJECT/.devcontainer/bin/drafting"
  if [ ! -f "$helper" ]; then
    bad "store-routing: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "store-routing: openspec is installed"
    return 0
  fi

  local base_config="$REPO/openspec/config.yaml"
  local base_change="$REPO/openspec/changes/add-drafting-repository"
  if [ ! -f "$base_config" ]; then
    bad "store-routing: base openspec/config.yaml exists"
    return 0
  fi

  # The base stays store-optional: no store line and no change routed into it.
  if grep -q '^store:' "$base_config"; then
    bad "store-routing: base openspec/config.yaml has no store line"
  else
    pass "store-routing: base openspec/config.yaml has no store line"
  fi
  if [ -d "$base_change" ]; then
    pass "store-routing: base openspec/ remains the control-plane root"
  else
    bad "store-routing: base openspec/ remains the control-plane root"
  fi
  local base_before
  base_before="$(sha256sum "$base_config" | awk '{print $1}')"

  # Record every routed invocation with argument boundaries.
  local shim="$ROOT/shim"
  mkdir -p "$shim"
  cat >"$shim/openspec" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do printf '<%s>' "\$arg"; done >>"$ROOT/openspec.log"
printf '\n' >>"$ROOT/openspec.log"
exec "$real_openspec" "\$@"
EOF
  chmod +x "$shim/openspec"
  export PATH="$shim:$PATH"

  local id="route-id"
  local store_path="$ROOT/store"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup "$id" --path "$store_path" \
    --no-init-git --json
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-routing: temporary local store is created"
  else
    bad "store-routing: temporary local store is created (got $RUN_STATUS)"
    return 0
  fi

  local change="route-change"
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/new.out" "$ROOT/new.err" \
    openspec new change "$change" --store="$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-routing: new change accepts --store"
  else
    bad "store-routing: new change accepts --store (got $RUN_STATUS)"
  fi
  if [ -d "$store_path/openspec/changes/$change" ]; then
    pass "store-routing: change lands under the temporary store"
  else
    bad "store-routing: change lands under the temporary store"
  fi
  if [ ! -e "$REPO/openspec/changes/$change" ]; then
    pass "store-routing: change is not created in the base root"
  else
    bad "store-routing: change is not created in the base root"
  fi

  # A minimal valid change so validate proves routing, not an empty change.
  local change_dir="$store_path/openspec/changes/$change"
  mkdir -p "$change_dir/specs/route-capability"
  cat >"$change_dir/proposal.md" <<'EOF'
# Proposal

Add a routed capability to the temporary store.
EOF
  cat >"$change_dir/tasks.md" <<'EOF'
# Tasks

- [ ] 1.1 Exercise the routed store.
EOF
  cat >"$change_dir/specs/route-capability/spec.md" <<'EOF'
# Spec Delta

## ADDED Requirements

### Requirement: Routed store receives the change

The drafting store SHALL own the change.

#### Scenario: Change is routed

- **WHEN** a change names the store
- **THEN** the store receives it.
EOF

  run_capture "$ROOT/status.out" "$ROOT/status.err" \
    openspec status --change "$change" --store="$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-routing: status runs against the store"
  else
    bad "store-routing: status runs against the store (got $RUN_STATUS)"
  fi
  run_capture "$ROOT/validate.out" "$ROOT/validate.err" \
    openspec validate "$change" --store="$id"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-routing: validate passes for the routed change"
  else
    bad "store-routing: validate passes for the routed change (got $RUN_STATUS)"
  fi
  run_capture "$ROOT/archive.out" "$ROOT/archive.err" \
    openspec archive "$change" --store="$id" -y
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "store-routing: archive runs against the store"
  else
    bad "store-routing: archive runs against the store (got $RUN_STATUS)"
  fi
  if find "$store_path/openspec/changes/archive" -mindepth 1 -maxdepth 1 \
    -type d -name "*-$change" -print -quit | grep -q .; then
    pass "store-routing: archive moves the change under the store"
  else
    bad "store-routing: archive moves the change under the store"
  fi

  # Every routed invocation carries the store as one --store=<id> argument.
  local routed total
  routed="$(grep -c . "$ROOT/openspec.log" || true)"
  total=0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    total=$((total + 1))
    if ! printf '%s\n' "$line" | grep -qF "<--store=$id>"; then
      bad "store-routing: routed invocation carries --store as one argument: $line"
    fi
  done <"$ROOT/openspec.log"
  if [ "$total" -ge 4 ] && [ "$routed" -ge 4 ]; then
    pass "store-routing: all routed commands carry --store as one argument"
  else
    bad "store-routing: all routed commands carry --store as one argument (got $total)"
  fi

  if [ "$base_before" = "$(sha256sum "$base_config" | awk '{print $1}')" ]; then
    pass "store-routing: routing leaves the base config read-only"
  else
    bad "store-routing: routing leaves the base config read-only"
  fi

  # The helper exposes the quoted flag and never evaluates shell text.
  helper_call() {
    run_capture "$ROOT/call.out" "$ROOT/call.err" \
      bash -c 'source "$1"; shift; "$@"' _ "$helper" "$@"
  }
  helper_call store_routing_flag "$id"
  if [ "$RUN_STATUS" -eq 0 ] && [ "$RUN_STDOUT" = "--store=$id" ]; then
    pass "store-routing: helper emits the store flag as one argument"
  else
    bad "store-routing: helper emits the store flag as one argument (got '$RUN_STDOUT', status $RUN_STATUS)"
  fi
  if grep -qF -- '--store="$id"' "$helper"; then
    pass "store-routing: helper constructs --store=\"\$id\" quoted"
  else
    bad "store-routing: helper constructs --store=\"\$id\" quoted"
  fi
  if grep -Eq '(^|[^[:alnum:]_])eval([^[:alnum:]_]|$)' "$helper"; then
    bad "store-routing: helper contains no eval"
  else
    pass "store-routing: helper contains no eval"
  fi
}

case_repo_visibility() {
  new_isolated_root
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer/bin"
  local source_helper="$REPO/.devcontainer/bin/repo"
  if [ ! -f "$source_helper" ]; then
    bad "repo-visibility: .devcontainer/bin/repo exists"
    return 0
  fi
  install -m 700 "$source_helper" "$PROJECT/.devcontainer/bin/repo"
  local helper="$PROJECT/.devcontainer/bin/repo"

  # The helper must never turn on shell tracing.
  if grep -Eq '(^|[^[:alnum:]_])set[[:space:]]+-[[:alnum:]]*x' "$source_helper"; then
    bad "repo-visibility: repo helper does not enable set -x"
  else
    pass "repo-visibility: repo helper does not enable set -x"
  fi

  # A fake gh on PATH records its argv and token exposure and returns a
  # visibility chosen by FAKE_VIS.
  local fakebin="$ROOT/bin"
  mkdir -p "$fakebin"
  cat >"$fakebin/gh" <<'EOF'
#!/usr/bin/env bash
{
  printf 'argv:'
  for arg in "$@"; do printf ' <%s>' "$arg"; done
  printf '\n'
  if [ -n "${GH_TOKEN:-}" ]; then
    printf 'gh-token: set\n'
  else
    printf 'gh-token: unset\n'
  fi
} >>"${GH_LOG:?}"
case "${FAKE_VIS:-private}" in
  private) printf '{"private":true,"visibility":"private"}\n' ;;
  public) printf '{"private":false,"visibility":"public"}\n' ;;
  internal) printf '{"private":false,"visibility":"internal"}\n' ;;
  contradictory) printf '{"private":false,"visibility":"mystery"}\n' ;;
  malformed) printf 'this is not json\n' ;;
  failure)
    printf 'Authorization: Bearer %s\n' "${GH_TOKEN:-}" >&2
    printf 'request failed for credential %s\n' "${GH_TOKEN:-}" >&2
    exit 1
    ;;
  *) printf '{}\n' ;;
esac
EOF
  chmod +x "$fakebin/gh"

  local synthetic_token='ghp_SYNTHETIC0123456789abcdefABCDEF'
  local log="$ROOT/gh.log"
  export GH_LOG="$log"
  : >"$log"

  local -a base=(env
    -u GH_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN
    -u GITHUB_APP_CLIENT_ID -u GITHUB_APP_ID -u GITHUB_APP_INSTALLATION_ID
    -u GITHUB_APP_PRIVATE_KEY_FILE -u GITHUB_APP_ENV_FILE -u GITHUB_ENV_FILE
    -u GH_HOST
    PATH="$fakebin:$PATH"
    HOME="$HOME"
    GITHUB_TOKEN="$synthetic_token"
    GITHUB_SERVER_URL=https://github.com
    GITHUB_API_URL=https://api.github.com
    FAKE_VIS=private)

  # Assert a command's stdout/stderr carry no token, auth header, or
  # credential-bearing URL.
  check_clean() {
    local label="$1" out="$2" err="$3" leaked=0 file
    for file in "$out" "$err"; do
      if grep -qF -- "$synthetic_token" "$file"; then
        bad "repo-visibility: $label leaks the synthetic token"
        leaked=1
      fi
      if grep -Eqi 'authorization[[:space:]]*:' "$file"; then
        bad "repo-visibility: $label leaks an Authorization header"
        leaked=1
      fi
      if grep -qE '://[^/@[:space:]]+@' "$file"; then
        bad "repo-visibility: $label prints a credential-bearing URL"
        leaked=1
      fi
    done
    if [ "$leaked" -eq 0 ]; then
      pass "repo-visibility: $label keeps secrets out of stdout and stderr"
    fi
  }

  # Private: stdout exactly private and exit 0.
  : >"$log"
  run_capture "$ROOT/private.out" "$ROOT/private.err" \
    "${base[@]}" FAKE_VIS=private "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "repo-visibility: private exits 0"
  else
    bad "repo-visibility: private exits 0 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "private" ]; then
    pass "repo-visibility: private prints exactly private"
  else
    bad "repo-visibility: private prints exactly private (got '$RUN_STDOUT')"
  fi
  check_clean "private" "$ROOT/private.out" "$ROOT/private.err"
  if [ -s "$log" ] && grep -qF '<repos/octo/private-repo>' "$log"; then
    pass "repo-visibility: private queries repos/<owner>/<name>"
  else
    bad "repo-visibility: private queries repos/<owner>/<name>"
  fi
  if grep -qF 'gh-token: set' "$log"; then
    pass "repo-visibility: private sends the selected token to gh"
  else
    bad "repo-visibility: private sends the selected token to gh"
  fi

  # Public: stdout public and exit 3.
  : >"$log"
  run_capture "$ROOT/public.out" "$ROOT/public.err" \
    "${base[@]}" FAKE_VIS=public "$helper" visibility octo/public-repo
  if [ "$RUN_STATUS" -eq 3 ]; then
    pass "repo-visibility: public exits 3"
  else
    bad "repo-visibility: public exits 3 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "public" ]; then
    pass "repo-visibility: public prints exactly public"
  else
    bad "repo-visibility: public prints exactly public (got '$RUN_STDOUT')"
  fi
  check_clean "public" "$ROOT/public.out" "$ROOT/public.err"

  # Internal visibility is unknown: exit 3.
  : >"$log"
  run_capture "$ROOT/internal.out" "$ROOT/internal.err" \
    "${base[@]}" FAKE_VIS=internal "$helper" visibility octo/internal-repo
  if [ "$RUN_STATUS" -eq 3 ] && [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: internal prints unknown and exits 3"
  else
    bad "repo-visibility: internal prints unknown and exits 3 (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  check_clean "internal" "$ROOT/internal.out" "$ROOT/internal.err"

  # A contradictory/non-public visibility value is unknown: exit 3.
  : >"$log"
  run_capture "$ROOT/contradictory.out" "$ROOT/contradictory.err" \
    "${base[@]}" FAKE_VIS=contradictory "$helper" visibility octo/mystery-repo
  if [ "$RUN_STATUS" -eq 3 ] && [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: contradictory API output prints unknown and exits 3"
  else
    bad "repo-visibility: contradictory API output prints unknown and exits 3 (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  check_clean "contradictory" "$ROOT/contradictory.out" "$ROOT/contradictory.err"

  # Malformed API output is unknown: exit 3.
  : >"$log"
  run_capture "$ROOT/malformed.out" "$ROOT/malformed.err" \
    "${base[@]}" FAKE_VIS=malformed "$helper" visibility octo/malformed-repo
  if [ "$RUN_STATUS" -eq 3 ] && [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: malformed API output prints unknown and exits 3"
  else
    bad "repo-visibility: malformed API output prints unknown and exits 3 (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  check_clean "malformed" "$ROOT/malformed.out" "$ROOT/malformed.err"

  # API failure with a synthetic token in stderr: unknown, exit 3, redacted.
  : >"$log"
  run_capture "$ROOT/failure.out" "$ROOT/failure.err" \
    "${base[@]}" FAKE_VIS=failure "$helper" visibility octo/failure-repo
  if [ "$RUN_STATUS" -eq 3 ]; then
    pass "repo-visibility: API failure exits 3"
  else
    bad "repo-visibility: API failure exits 3 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: API failure prints exactly unknown"
  else
    bad "repo-visibility: API failure prints exactly unknown (got '$RUN_STDOUT')"
  fi
  if grep -qF '[REDACTED]' "$ROOT/failure.err"; then
    pass "repo-visibility: API failure stderr is redacted"
  else
    bad "repo-visibility: API failure stderr is redacted"
  fi
  check_clean "API failure" "$ROOT/failure.out" "$ROOT/failure.err"

  # Invalid slug: exit 2 before any gh invocation.
  : >"$log"
  run_capture "$ROOT/invalid.out" "$ROOT/invalid.err" \
    "${base[@]}" FAKE_VIS=private "$helper" visibility octo/private/extra
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "repo-visibility: invalid slug exits 2"
  else
    bad "repo-visibility: invalid slug exits 2 (got $RUN_STATUS)"
  fi
  if [ -z "$RUN_STDOUT" ]; then
    pass "repo-visibility: invalid slug writes nothing to stdout"
  else
    bad "repo-visibility: invalid slug writes nothing to stdout (got '$RUN_STDOUT')"
  fi
  if [ ! -s "$log" ]; then
    pass "repo-visibility: invalid slug invokes no gh"
  else
    bad "repo-visibility: invalid slug invokes no gh"
  fi
  check_clean "invalid slug" "$ROOT/invalid.out" "$ROOT/invalid.err"

  # A mismatched GH_HOST exits 3 and sends no token.
  : >"$log"
  run_capture "$ROOT/ghhost.out" "$ROOT/ghhost.err" \
    "${base[@]}" FAKE_VIS=private GH_HOST=other.example \
    "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 3 ] && [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: mismatched GH_HOST prints unknown and exits 3"
  else
    bad "repo-visibility: mismatched GH_HOST prints unknown and exits 3 (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  if [ ! -s "$log" ]; then
    pass "repo-visibility: mismatched GH_HOST invokes no gh"
  else
    bad "repo-visibility: mismatched GH_HOST invokes no gh"
  fi
  check_clean "mismatched GH_HOST" "$ROOT/ghhost.out" "$ROOT/ghhost.err"

  # A mismatched GITHUB_API_URL exits 3 and sends no token.
  : >"$log"
  run_capture "$ROOT/apihost.out" "$ROOT/apihost.err" \
    "${base[@]}" FAKE_VIS=private GITHUB_API_URL=https://api.other.example \
    "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 3 ] && [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: mismatched API host prints unknown and exits 3"
  else
    bad "repo-visibility: mismatched API host prints unknown and exits 3 (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  if [ ! -s "$log" ]; then
    pass "repo-visibility: mismatched API host invokes no gh"
  else
    bad "repo-visibility: mismatched API host invokes no gh"
  fi
  check_clean "mismatched API host" "$ROOT/apihost.out" "$ROOT/apihost.err"

  # A credential-bearing server URL is never printed on success.
  : >"$log"
  run_capture "$ROOT/credurl.out" "$ROOT/credurl.err" \
    "${base[@]}" FAKE_VIS=private \
    GITHUB_SERVER_URL="https://user:$synthetic_token@github.com" \
    GITHUB_API_URL=https://api.github.com \
    "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 0 ] && [ "$RUN_STDOUT" = "private" ]; then
    pass "repo-visibility: credential-bearing server URL still prints only private"
  else
    bad "repo-visibility: credential-bearing server URL still prints only private (status $RUN_STATUS, got '$RUN_STDOUT')"
  fi
  check_clean "credential-bearing server URL" "$ROOT/credurl.out" "$ROOT/credurl.err"

  # usage lists the new command without changing the old ones.
  run_capture "$ROOT/help.out" "$ROOT/help.err" "$helper" --help
  if grep -Eq 'repo visibility <owner>/<repo>' "$ROOT/help.out"; then
    pass "repo-visibility: usage lists repo visibility <owner>/<repo>"
  else
    bad "repo-visibility: usage lists repo visibility <owner>/<repo>"
  fi
  local command
  for command in clone fork list switch pr worktree; do
    if grep -Eq "(^|[[:space:]])repo $command([[:space:]]|$)" "$ROOT/help.out"; then
      pass "repo-visibility: usage still lists repo $command"
    else
      bad "repo-visibility: usage still lists repo $command"
    fi
  done

  # A configured GitHub App whose check fails is an auth error: visibility
  # prints unknown and exits 3, redacts the helper's stderr, and sends no token.
  : >"$ROOT/app.env"
  cat >"$PROJECT/.devcontainer/bin/gh-app-token" <<EOF
#!/usr/bin/env bash
printf 'Authorization: Bearer %s\n' '$synthetic_token' >&2
printf 'app check failed for %s\n' '$synthetic_token' >&2
exit 1
EOF
  chmod +x "$PROJECT/.devcontainer/bin/gh-app-token"

  : >"$log"
  run_capture "$ROOT/appfail.out" "$ROOT/appfail.err" \
    "${base[@]}" GITHUB_APP_ID=dummy-app-id \
    GITHUB_APP_ENV_FILE="$ROOT/app.env" \
    "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 3 ]; then
    pass "repo-visibility: App-check failure exits 3"
  else
    bad "repo-visibility: App-check failure exits 3 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "unknown" ]; then
    pass "repo-visibility: App-check failure prints exactly unknown"
  else
    bad "repo-visibility: App-check failure prints exactly unknown (got '$RUN_STDOUT')"
  fi
  if grep -qF '[REDACTED]' "$ROOT/appfail.err"; then
    pass "repo-visibility: App-check failure stderr is redacted"
  else
    bad "repo-visibility: App-check failure stderr is redacted"
  fi
  if [ ! -s "$log" ]; then
    pass "repo-visibility: App-check failure invokes no gh"
  else
    bad "repo-visibility: App-check failure invokes no gh"
  fi
  check_clean "App-check failure" "$ROOT/appfail.out" "$ROOT/appfail.err"

  # Existing app-configured commands keep the exit-1 behavior.
  : >"$log"
  run_capture "$ROOT/apppr.out" "$ROOT/apppr.err" \
    "${base[@]}" GITHUB_APP_ID=dummy-app-id \
    GITHUB_APP_ENV_FILE="$ROOT/app.env" \
    "$helper" pr 1
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "repo-visibility: existing app-configured pr still exits 1"
  else
    bad "repo-visibility: existing app-configured pr still exits 1 (got $RUN_STATUS)"
  fi
  if [ -z "$RUN_STDOUT" ]; then
    pass "repo-visibility: existing app-configured pr writes nothing to stdout"
  else
    bad "repo-visibility: existing app-configured pr writes nothing to stdout (got '$RUN_STDOUT')"
  fi
  if grep -qF 'repo: GitHub App authentication check failed; refusing to fall back to a PAT' \
    "$ROOT/apppr.err"; then
    pass "repo-visibility: existing app-configured pr keeps its diagnostic"
  else
    bad "repo-visibility: existing app-configured pr keeps its diagnostic"
  fi
  if [ ! -s "$log" ]; then
    pass "repo-visibility: existing app-configured pr invokes no gh"
  else
    bad "repo-visibility: existing app-configured pr invokes no gh"
  fi
}

case_example_config() {
  local example="$REPO/.devcontainer/drafting.example.json"
  if [ ! -f "$example" ]; then
    bad "example-config: .devcontainer/drafting.example.json exists"
    return 0
  fi
  pass "example-config: .devcontainer/drafting.example.json exists"

  local parsed
  if ! parsed="$(python3 - "$example" 2>&1 <<'PY'
import json
import sys

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError) as exc:
    print("cannot parse JSON: %s" % exc)
    raise SystemExit(1)

if not isinstance(data, dict):
    print("config root is not a JSON object")
    raise SystemExit(1)

required = [
    "version", "mode", "repo", "path", "store", "openspec_root",
    "layout", "visibility", "verified_at",
]
missing = [key for key in required if key not in data]
if missing:
    print("missing key(s): %s" % ", ".join(missing))
    raise SystemExit(1)

layout = data["layout"]
if not isinstance(layout, dict):
    print("layout is not a JSON object")
    raise SystemExit(1)
layout_keys = ["docs", "specs", "changes", "issues", "ledger"]
missing = [key for key in layout_keys if key not in layout]
if missing:
    print("missing layout key(s): %s" % ", ".join(missing))
    raise SystemExit(1)

for key in ("version", "mode", "repo", "path", "store", "openspec_root",
            "visibility", "verified_at"):
    print("%s=%s" % (key.upper(), data[key]))
for key in layout_keys:
    print("%s=%s" % (key.upper(), layout[key]))
PY
)"; then
    bad "example-config: example parses as JSON with every key ($parsed)"
    return 0
  fi
  pass "example-config: example parses as JSON with every key"

  example_field() {
    printf '%s\n' "$parsed" | sed -n "s/^$1=//p"
  }
  local value
  for value in VERSION MODE REPO PATH STORE OPENSPEC_ROOT VISIBILITY \
    VERIFIED_AT DOCS SPECS CHANGES ISSUES LEDGER; do
    if [ -n "$(example_field "$value")" ]; then
      pass "example-config: has a non-empty $value value"
    else
      bad "example-config: has a non-empty $value value"
    fi
  done
  if [ "$(example_field VERSION)" = "1" ]; then
    pass "example-config: version is 1"
  else
    bad "example-config: version is 1 (got '$(example_field VERSION)')"
  fi
  if [ "$(example_field MODE)" = "remote" ]; then
    pass "example-config: mode is remote"
  else
    bad "example-config: mode is remote (got '$(example_field MODE)')"
  fi
  if [ "$(example_field SPECS)" = "openspec/specs" ]; then
    pass "example-config: layout.specs uses the openspec/specs default"
  else
    bad "example-config: layout.specs uses the openspec/specs default (got '$(example_field SPECS)')"
  fi
  if [ "$(example_field CHANGES)" = "openspec/changes" ]; then
    pass "example-config: layout.changes uses the openspec/changes default"
  else
    bad "example-config: layout.changes uses the openspec/changes default (got '$(example_field CHANGES)')"
  fi
  local layout_name
  for layout_name in docs issues ledger; do
    if [ "$(example_field "${layout_name^^}")" = "$layout_name" ]; then
      pass "example-config: layout.$layout_name is the '$layout_name' default"
    else
      bad "example-config: layout.$layout_name is the '$layout_name' default (got '$(example_field "${layout_name^^}")')"
    fi
  done

  if [ "$(example_field REPO)" = "<owner>/<name>" ]; then
    pass "example-config: repo is a placeholder slug"
  else
    bad "example-config: repo is a placeholder slug (got '$(example_field REPO)')"
  fi
  if [ "$(example_field STORE)" = "<store-id>" ]; then
    pass "example-config: store is a placeholder ID"
  else
    bad "example-config: store is a placeholder ID (got '$(example_field STORE)')"
  fi
  if [ "$(example_field PATH)" = "/workspace/repos/<owner>/<name>" ]; then
    pass "example-config: path is a placeholder path"
  else
    bad "example-config: path is a placeholder path (got '$(example_field PATH)')"
  fi

  # The example must not name a real owner, repository, token, or credential
  # URL. Derive the base repository identity without writing it into the test.
  local origin base_slug="" base_owner=""
  origin="$(git -C "$REPO" remote get-url origin 2>/dev/null || true)"
  case "$origin" in
    *github.com[:/]*)
      base_slug="${origin##*github.com}"
      base_slug="${base_slug#[:/]}"
      base_slug="${base_slug%.git}"
      base_owner="${base_slug%%/*}"
      ;;
  esac
  if [ -n "$base_slug" ] && grep -qiF -- "$base_slug" "$example"; then
    bad "example-config: example does not name the real base repository"
  else
    pass "example-config: example does not name the real base repository"
  fi
  if [ -n "$base_owner" ] && grep -qiF -- "$base_owner" "$example"; then
    bad "example-config: example does not name the real owner"
  else
    pass "example-config: example does not name the real owner"
  fi
  if grep -Eq 'ghp_[A-Za-z0-9]{10,}|github_pat_[A-Za-z0-9_]+|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY|://[^/@[:space:]]+@' "$example"; then
    bad "example-config: example carries no token or credential URL"
  else
    pass "example-config: example carries no token or credential URL"
  fi
  if grep -Eq 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' "$example"; then
    bad "example-config: example carries no concrete GitHub repository URL"
  else
    pass "example-config: example carries no concrete GitHub repository URL"
  fi

  if git -C "$REPO" ls-files --error-unmatch -- \
    .devcontainer/drafting.example.json >/dev/null 2>&1; then
    pass "example-config: example file is tracked"
  else
    bad "example-config: example file is tracked"
  fi
}

case_precedence() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "precedence: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local config_root="$ROOT/config-root"
  local fallback="$PROJECT/.drafting"
  mkdir -p "$config_root" "$fallback"
  chmod 700 "$fallback"
  write_store_metadata "$REPO_ROOT/env-owner/env-repo" "env-store"
  write_store_metadata "$REPO_ROOT/cli-owner/cli-repo" "cli-store"
  write_config "$PROJECT/.devcontainer/drafting.json" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "openspec_root": "openspec",
  "layout": {
    "docs": "docs",
    "specs": "openspec/specs",
    "changes": "openspec/changes",
    "issues": "issues",
    "ledger": "ledger"
  },
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON

  # Config beats the existing fallback.
  call_resolve
  assert_resolve_status "precedence: config" 0
  assert_resolve_field "precedence: config" SOURCE config
  assert_resolve_field "precedence: config" MODE remote
  assert_resolve_field "precedence: config" ROOT "$(realpath -m -- "$config_root")"
  assert_resolve_field "precedence: config" STORE cfg-store
  assert_resolve_field "precedence: config" VISIBILITY private
  assert_resolve_field "precedence: config" OPENSPEC_ROOT openspec
  assert_resolve_field "precedence: config" SPECS openspec/specs
  assert_resolve_field "precedence: config" CHANGES openspec/changes

  # DRAFTING_REPO beats the config and takes its store from clone metadata.
  export DRAFTING_REPO="env-owner/env-repo"
  call_resolve
  assert_resolve_status "precedence: environment" 0
  assert_resolve_field "precedence: environment" SOURCE env
  assert_resolve_field "precedence: environment" MODE remote
  assert_resolve_field "precedence: environment" ROOT "$(realpath -m -- "$REPO_ROOT/env-owner/env-repo")"
  assert_resolve_field "precedence: environment" STORE env-store
  assert_resolve_field "precedence: environment" VISIBILITY unknown

  # The CLI beats DRAFTING_REPO.
  call_resolve --repo cli-owner/cli-repo
  assert_resolve_status "precedence: cli" 0
  assert_resolve_field "precedence: cli" SOURCE cli
  assert_resolve_field "precedence: cli" MODE remote
  assert_resolve_field "precedence: cli" ROOT "$(realpath -m -- "$REPO_ROOT/cli-owner/cli-repo")"
  assert_resolve_field "precedence: cli" STORE cli-store
  assert_resolve_field "precedence: cli" VISIBILITY unknown

  # A CLI repo and a CLI local path cannot be combined.
  call_resolve --repo cli-owner/cli-repo --local "$ROOT/local"
  assert_resolve_status "precedence: --repo with --local" 2

  # With no CLI, environment, or config, the existing fallback wins.
  unset DRAFTING_REPO
  rm -f "$PROJECT/.devcontainer/drafting.json"
  call_resolve
  assert_resolve_status "precedence: fallback" 0
  assert_resolve_field "precedence: fallback" SOURCE fallback
  assert_resolve_field "precedence: fallback" MODE fallback
  assert_resolve_field "precedence: fallback" ROOT "$(realpath -m -- "$fallback")"
  assert_resolve_field "precedence: fallback" VISIBILITY local-only
  assert_resolve_field "precedence: fallback" OPENSPEC_ROOT openspec
  assert_resolve_field "precedence: fallback" SPECS openspec/specs
  assert_resolve_field "precedence: fallback" CHANGES openspec/changes
}

case_invalid_config() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "invalid-config: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local fallback="$PROJECT/.drafting"
  mkdir -p "$fallback"
  chmod 700 "$fallback"

  # A malformed config is a syntax error, not a reason to use the fallback.
  printf '{not json\n' >"$cfg"
  chmod 600 "$cfg"
  call_resolve
  assert_resolve_status "invalid-config: malformed JSON" 2

  # An unknown top-level key is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z",
  "bogus": true
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: unknown key" 2

  # An unknown layout key is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "layout": {"docs": "docs", "wiki": "wiki"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: unknown layout key" 2

  # A null layout is the wrong type; an escaping or absolute layout is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "layout": null,
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: null layout" 2
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "layout": {"specs": "../escape"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: layout value containing .." 2
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "layout": {"docs": "/absolute"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: absolute layout value" 2

  # A duplicate key is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "repo": "other-owner/other-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: duplicate key" 2

  # A non-object root and a wrong version are refused.
  write_config "$cfg" <<'JSON'
[]
JSON
  call_resolve
  assert_resolve_status "invalid-config: non-object root" 2
  write_config "$cfg" <<'JSON'
{
  "version": 2,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: version other than 1" 2

  # An invalid mode is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "cloud",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: invalid mode" 2

  # DRAFTING_REPO is a remote slug only, never a local path.
  rm -f "$cfg"
  export DRAFTING_REPO="$ROOT/some/local/path"
  call_resolve
  assert_resolve_status "invalid-config: local path in DRAFTING_REPO" 2
  export DRAFTING_REPO="owner/repo extra"
  call_resolve
  assert_resolve_status "invalid-config: whitespace in DRAFTING_REPO" 2
  export DRAFTING_REPO="owner/repo;echo"
  call_resolve
  assert_resolve_status "invalid-config: metacharacter in DRAFTING_REPO" 2
  unset DRAFTING_REPO

  # --repo and --local together is a usage error.
  call_resolve --repo cli-owner/cli-repo --local "$ROOT/local"
  assert_resolve_status "invalid-config: --repo with --local" 2

  # A missing store ID resolves no root.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: missing store" 2

  # An invalid higher layer fails closed even when a valid config exists.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  export DRAFTING_REPO="$ROOT/some/local/path"
  call_resolve
  assert_resolve_status "invalid-config: invalid environment with valid config" 2
  unset DRAFTING_REPO
  call_resolve --repo /not/a/slug
  assert_resolve_status "invalid-config: invalid CLI repo with valid config" 2
  call_resolve --repo cli-owner/cli-repo --local "$ROOT/local"
  assert_resolve_status "invalid-config: CLI conflict with valid config" 2

  # A tracked config is refused even at mode 600.
  local tracked="$PROJECT/.devcontainer/configs/tracked.json"
  write_config "$tracked" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  git -C "$PROJECT" add -f .devcontainer/configs/tracked.json
  export DRAFTING_CONFIG="$tracked"
  call_resolve
  assert_resolve_status "invalid-config: tracked config" 2
  unset DRAFTING_CONFIG

  # An unignored config is refused.
  local unignored="$PROJECT/unignored.json"
  write_config "$unignored" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  export DRAFTING_CONFIG="$unignored"
  call_resolve
  assert_resolve_status "invalid-config: unignored config" 2
  unset DRAFTING_CONFIG

  # A config outside the project root is refused even when it is mode 600.
  local outside="$ROOT/outside.json"
  write_config "$outside" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  export DRAFTING_CONFIG="$outside"
  call_resolve
  assert_resolve_status "invalid-config: config outside the project root" 2
  unset DRAFTING_CONFIG

  # A mode-644 config is refused.
  write_config "$cfg" <<'JSON'
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "cfg-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  chmod 644 "$cfg"
  call_resolve
  assert_resolve_status "invalid-config: mode 644 config" 2

  # A local config must not claim private, public, or unknown.
  local local_root="$ROOT/local-root"
  mkdir -p "$local_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$local_root",
  "store": "local-store",
  "visibility": "private"
}
JSON
  call_resolve
  assert_resolve_status "invalid-config: local config claiming private" 2

  # A missing DRAFTING_CONFIG file is refused, never ignored.
  export DRAFTING_CONFIG="$PROJECT/.devcontainer/configs/absent.json"
  call_resolve
  assert_resolve_status "invalid-config: missing DRAFTING_CONFIG file" 2
  unset DRAFTING_CONFIG
}

case_store_config() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "store-config: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  mkdir -p "$config_root"

  # openspec_root defaults to openspec, the layout follows it, and a remote
  # path defaults to <REPO_ROOT>/<owner>/<name>.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "store": "custom-store",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "store-config: default openspec_root" 0
  assert_resolve_field "store-config: default openspec_root" OPENSPEC_ROOT openspec
  assert_resolve_field "store-config: default openspec_root" SPECS openspec/specs
  assert_resolve_field "store-config: default openspec_root" CHANGES openspec/changes
  assert_resolve_field "store-config: default openspec_root" ROOT "$(realpath -m -- "$REPO_ROOT/cfg-owner/cfg-repo")"

  # store and openspec_root are carried through; layout follows openspec_root.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "custom-store",
  "openspec_root": "control",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "store-config: openspec_root default layout" 0
  assert_resolve_field "store-config: openspec_root default layout" SOURCE config
  assert_resolve_field "store-config: openspec_root default layout" STORE custom-store
  assert_resolve_field "store-config: openspec_root default layout" OPENSPEC_ROOT control
  assert_resolve_field "store-config: openspec_root default layout" DOCS docs
  assert_resolve_field "store-config: openspec_root default layout" SPECS control/specs
  assert_resolve_field "store-config: openspec_root default layout" CHANGES control/changes
  assert_resolve_field "store-config: openspec_root default layout" ISSUES issues
  assert_resolve_field "store-config: openspec_root default layout" LEDGER ledger

  # Explicit layout overrides are carried through.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "custom-store",
  "openspec_root": "control",
  "layout": {
    "docs": "documents",
    "specs": "control/specs",
    "changes": "control/changes",
    "issues": "notes",
    "ledger": "evidence"
  },
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "store-config: layout override" 0
  assert_resolve_field "store-config: layout override" DOCS documents
  assert_resolve_field "store-config: layout override" SPECS control/specs
  assert_resolve_field "store-config: layout override" CHANGES control/changes
  assert_resolve_field "store-config: layout override" ISSUES notes
  assert_resolve_field "store-config: layout override" LEDGER evidence

  # An explicit --store beats the config store.
  call_resolve --store cli-store
  assert_resolve_status "store-config: --store precedence" 0
  assert_resolve_field "store-config: --store precedence" STORE cli-store

  # A custom ignored mode-600 config selected by DRAFTING_CONFIG is accepted.
  local custom="$PROJECT/.devcontainer/configs/custom.json"
  write_config "$custom" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store-2",
  "openspec_root": "planning",
  "layout": {"docs": "notes", "specs": "planning/specs", "changes": "planning/changes", "issues": "tickets", "ledger": "log"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  export DRAFTING_CONFIG="$custom"
  call_resolve
  assert_resolve_status "store-config: DRAFTING_CONFIG" 0
  assert_resolve_field "store-config: DRAFTING_CONFIG" SOURCE config
  assert_resolve_field "store-config: DRAFTING_CONFIG" STORE cfg-store-2
  assert_resolve_field "store-config: DRAFTING_CONFIG" OPENSPEC_ROOT planning
  assert_resolve_field "store-config: DRAFTING_CONFIG" DOCS notes
  assert_resolve_field "store-config: DRAFTING_CONFIG" SPECS planning/specs
  assert_resolve_field "store-config: DRAFTING_CONFIG" CHANGES planning/changes
  assert_resolve_field "store-config: DRAFTING_CONFIG" ISSUES tickets
  assert_resolve_field "store-config: DRAFTING_CONFIG" LEDGER log
  unset DRAFTING_CONFIG

  # A local config is local-only and carries its store and paths.
  local local_root="$ROOT/local-store"
  mkdir -p "$local_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$local_root",
  "store": "local-store",
  "openspec_root": "openspec"
}
JSON
  call_resolve
  assert_resolve_status "store-config: local config" 0
  assert_resolve_field "store-config: local config" SOURCE config
  assert_resolve_field "store-config: local config" MODE local
  assert_resolve_field "store-config: local config" ROOT "$(realpath -m -- "$local_root")"
  assert_resolve_field "store-config: local config" STORE local-store
  assert_resolve_field "store-config: local config" VISIBILITY local-only
  assert_resolve_field "store-config: local config" SPECS openspec/specs
  assert_resolve_field "store-config: local config" CHANGES openspec/changes

  # A missing local directory is a root-unavailable condition, not syntax.
  local missing_root="$ROOT/missing-local-store"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$missing_root",
  "store": "local-store"
}
JSON
  call_resolve
  assert_resolve_status "store-config: missing local directory" 4
}

# With no arguments run every case; named arguments still select cases.
if [ "$#" -eq 0 ]; then
  set -- helper fallback-path fallback-ignore store-capability \
    store-registry store-routing repo-visibility example-config precedence \
    invalid-config store-config
fi

for requested in "$@"; do
  case "$requested" in
    helper) case_helper ;;
    fallback-path) case_fallback_path ;;
    fallback-ignore) case_fallback_ignore ;;
    store-capability) case_store_capability ;;
    store-registry) case_store_registry ;;
    store-routing) case_store_routing ;;
    repo-visibility) case_repo_visibility ;;
    example-config) case_example_config ;;
    precedence) case_precedence ;;
    invalid-config) case_invalid_config ;;
    store-config) case_store_config ;;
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
