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

if [ "$#" -eq 0 ]; then
  printf 'Usage: %s helper fallback-path fallback-ignore store-capability store-registry store-routing\n' \
    "$(basename -- "$0")" >&2
  exit 2
fi

for requested in "$@"; do
  case "$requested" in
    helper) case_helper ;;
    fallback-path) case_fallback_path ;;
    fallback-ignore) case_fallback_ignore ;;
    store-capability) case_store_capability ;;
    store-registry) case_store_registry ;;
    store-routing) case_store_routing ;;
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
