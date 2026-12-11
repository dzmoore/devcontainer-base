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

# Create a disposable Git project with the real host-init.sh and .gitignore.
make_host_init_project() {
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer" "$PROJECT/sub"
  cp "$REPO/.devcontainer/host-init.sh" "$PROJECT/.devcontainer/host-init.sh"
  cp "$REPO/.gitignore" "$PROJECT/.gitignore"
  git init -q "$PROJECT"
  git init -q --bare "$ROOT/remote.git"
  git -C "$PROJECT" remote add origin "$ROOT/remote.git"
}

# Create a disposable Git project that carries the drafting ignore patterns and
# a copy of the helper. Config cases write ignored, mode-600 files under it.
make_config_fixture() {  PROJECT="$ROOT/project"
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

# Assemble a credential-bearing URL at runtime so this tracked test source never
# contains a literal userinfo URL for the static privacy scan to flag. The fourth
# argument is an optional path under the host.
credential_url() {
  local user="$1" secret="$2" host="$3" path="${4:-}" at
  at="$(printf '\100')"
  if [ -n "$path" ]; then
    printf 'https://%s:%s%s%s/%s\n' "$user" "$secret" "$at" "$host" "$path"
  else
    printf 'https://%s:%s%s%s\n' "$user" "$secret" "$at" "$host"
  fi
}

# Write OpenSpec store metadata for a disposable remote clone.
write_store_metadata() {
  local root="$1" id="$2"
  mkdir -p "$root/.openspec-store"
  printf 'version: 1\nid: %s\n' "$id" >"$root/.openspec-store/store.yaml"
}

# Create a disposable Git project with a helper copy and the drafting ignore
# rules. Pass 0 as the second argument to leave .drafting unignored so a case can
# prove the ignore refusal.
make_git_project() {
  local dir="$1" ignore_drafting="${2:-1}"
  if [ ! -f "$REPO/.devcontainer/bin/drafting" ]; then
    return 1
  fi
  mkdir -p "$dir/.devcontainer/bin"
  install -m 700 "$REPO/.devcontainer/bin/drafting" \
    "$dir/.devcontainer/bin/drafting"
  {
    if [ "$ignore_drafting" -eq 1 ]; then
      printf '/.drafting/\n'
    fi
    printf '/.devcontainer/drafting.json\n/.devcontainer/.drafting.lock\n/.devcontainer/configs/\n'
  } >"$dir/.gitignore"
  git init -q "$dir"
}

# ---------------------------------------------------------------------------
# Remote fixtures for init --repo and ensure
#
# A disposable project carries a copy of the real drafting helper and a sibling
# stub `repo` helper. The stub answers visibility from STUB_VISIBILITY and clones
# a local bare fixture from STUB_REMOTES; REPO_ROOT points the helper at the same
# temp tree. No test reaches the network.
# ---------------------------------------------------------------------------

make_remote_project() {
  PROJECT="$ROOT/project"
  mkdir -p "$PROJECT/.devcontainer/bin"
  if [ ! -f "$REPO/.devcontainer/bin/drafting" ]; then
    return 1
  fi
  install -m 700 "$REPO/.devcontainer/bin/drafting" \
    "$PROJECT/.devcontainer/bin/drafting"
  cat >"$PROJECT/.devcontainer/bin/repo" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${STUB_REPO_LOG:-}" ]; then
  printf '%s %s\n' "${1:-}" "${2:-}" >>"$STUB_REPO_LOG"
fi
case "${1:-}" in
  visibility)
    [ "$#" -eq 2 ] || { printf 'stub repo: visibility needs a slug\n' >&2; exit 2; }
    visibility="${STUB_VISIBILITY:-private}"
    printf '%s\n' "$visibility"
    [ "$visibility" = "private" ] && exit 0
    exit 3
    ;;
  clone)
    [ "$#" -eq 2 ] || { printf 'stub repo: clone needs a slug\n' >&2; exit 2; }
    slug="$2"
    source="${STUB_REMOTES:?}/${slug//\//__}.git"
    destination="${REPO_ROOT:?}/$slug"
    if [ ! -d "$source" ]; then
      printf 'stub repo: clone failed for %s\n' "$slug" >&2
      exit 1
    fi
    if [ -e "$destination" ]; then
      printf 'stub repo: destination already exists: %s\n' "$destination" >&2
      exit 1
    fi
    mkdir -p "$(dirname -- "$destination")"
    if [ "${STUB_CLONE_SYMLINK:-0}" = "1" ]; then
      real_destination="${destination}-real"
      git clone -q -- "$source" "$real_destination" || exit 1
      ln -s "$real_destination" "$destination"
      printf '%s\n' "$destination"
      exit 0
    fi
    git clone -q -- "$source" "$destination"
    if [ -n "${STUB_ORIGIN_URL:-}" ]; then
      git -C "$destination" remote set-url origin "$STUB_ORIGIN_URL"
    fi
    if [ "${STUB_CREDENTIAL_ORIGIN:-0}" = "1" ]; then
      git -C "$destination" remote set-url origin "${STUB_CREDENTIAL_URL:?}"
    fi
    if [ "${STUB_MISSING_ORIGIN:-0}" = "1" ]; then
      git -C "$destination" remote remove origin
    fi
    printf '%s\n' "$destination"
    ;;
  *)
    printf 'stub repo: unsupported command %s\n' "${1:-}" >&2
    exit 2
    ;;
esac
EOF
  chmod 700 "$PROJECT/.devcontainer/bin/repo"
  cat >"$PROJECT/.gitignore" <<'EOF'
/.drafting/
/.devcontainer/drafting.json
/.devcontainer/.drafting.lock
/.devcontainer/configs/
EOF
  git init -q "$PROJECT"
  export REPO_ROOT="$ROOT/repos"
  export STUB_REMOTES="$ROOT/remotes"
  export STUB_REPO_LOG="$ROOT/repo.log"
  mkdir -p "$REPO_ROOT" "$STUB_REMOTES"
  : >"$STUB_REPO_LOG"
}

# Publish a prepared work tree as a bare fixture keyed by <owner>/<name>.
publish_remote_fixture() {
  local slug="$1" work="$2" bare
  bare="$STUB_REMOTES/${slug//\//__}.git"
  rm -rf -- "$bare"
  git -C "$work" init -q
  git -C "$work" config user.email fixture@example.invalid
  git -C "$work" config user.name fixture
  git -C "$work" add -A
  git -C "$work" commit -qm fixture >/dev/null
  git clone -q --bare -- "$work" "$bare"
}

fixture_work_dir() {
  printf '%s\n' "$ROOT/fixtures/${1//\//__}"
}

# An existing healthy OpenSpec store with committed metadata, left unregistered
# so init and ensure must register it.
make_remote_store_fixture() {
  local slug="$1" id="$2" work
  work="$(fixture_work_dir "$slug")"
  mkdir -p "$work"
  openspec store setup "$id" --path "$work" --no-init-git --json >/dev/null
  openspec store unregister "$id" --json >/dev/null 2>&1 || true
  printf 'fixture\n' >"$work/README.md"
  publish_remote_fixture "$slug" "$work"
}

# An existing nested OpenSpec store inside a Git fixture, left unregistered so
# ensure must register the nested root rather than the clone root.
make_remote_nested_store_fixture() {
  local slug="$1" id="$2" store_path="$3" work
  work="$(fixture_work_dir "$slug")"
  mkdir -p "$work"
  openspec store setup "$id" --path "$work/$store_path" --no-init-git --json >/dev/null
  openspec store unregister "$id" --json >/dev/null 2>&1 || true
  printf 'fixture\n' >"$work/README.md"
  publish_remote_fixture "$slug" "$work"
}

# A Git fixture with an OpenSpec root and hand-written metadata. Used for an ID
# that another registry entry already holds and for version/ID validation.
make_remote_metadata_fixture() {
  local slug="$1" id="$2" version="${3:-1}" work
  work="$(fixture_work_dir "$slug")"
  mkdir -p "$work"
  openspec init --tools none --no-animation "$work" >/dev/null
  mkdir -p "$work/.openspec-store"
  printf 'version: %s\nid: %s\n' "$version" "$id" \
    >"$work/.openspec-store/store.yaml"
  printf 'fixture\n' >"$work/README.md"
  publish_remote_fixture "$slug" "$work"
}

# A rootless Git fixture: a plain repository with no openspec/ directory.
make_remote_plain_fixture() {
  local slug="$1" with_root="${2:-0}" work
  work="$(fixture_work_dir "$slug")"
  mkdir -p "$work"
  if [ "$with_root" = "openspec" ]; then
    openspec init --tools none --no-animation "$work" >/dev/null
  fi
  printf 'fixture\n' >"$work/README.md"
  publish_remote_fixture "$slug" "$work"
}

clone_remote_fixture() {
  local slug="$1" destination
  destination="$REPO_ROOT/$slug"
  mkdir -p "$(dirname -- "$destination")"
  git clone -q -- "$STUB_REMOTES/${slug//\//__}.git" "$destination"
  printf '%s\n' "$destination"
}

# Read one top-level key from a JSON config file. A missing key prints the
# sentinel <missing> so an assertion can distinguish it from an empty string.
config_value() {
  python3 - "$1" "$2" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)
key = sys.argv[2]
if key not in data:
    print("<missing>")
elif isinstance(data[key], bool):
    print("true" if data[key] else "false")
else:
    print(data[key])
PY
}

assert_config_value() {
  local label="$1" file="$2" key="$3" want="$4" got
  if ! got="$(config_value "$file" "$key" 2>/dev/null)"; then
    bad "$label: $key=$want (unreadable config)"
    return 0
  fi
  if [ "$got" = "$want" ]; then
    pass "$label: $key=$want"
  else
    bad "$label: $key=$want (got '$got')"
  fi
}

assert_config_key_absent() {
  local label="$1" file="$2" key="$3"
  if python3 - "$file" "$key" 2>/dev/null <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)
sys.exit(0 if sys.argv[2] in data else 1)
PY
  then
    bad "$label: key $key is absent"
  else
    pass "$label: key $key is absent"
  fi
}

assert_mode() {
  local label="$1" path="$2" want="$3" got
  got="$(stat -c '%a' -- "$path" 2>/dev/null || true)"
  if [ "$got" = "$want" ]; then
    pass "$label: mode $want"
  else
    bad "$label: mode $want (got ${got:-missing})"
  fi
}

# True when the store doctor JSON reports a healthy OpenSpec root and valid
# metadata for the ID.
doctor_healthy() {
  local id="$1"
  openspec store doctor "$id" --json 2>/dev/null | python3 -c '
import json
import sys

identifier = sys.argv[1]
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
for store in data.get("stores", []):
    if store.get("id") != identifier:
        continue
    root = store.get("openspec_root") or {}
    metadata = store.get("metadata") or {}
    errors = [
        item for item in (store.get("status") or [])
        if item.get("severity") == "error"
    ]
    if root.get("healthy") is True and metadata.get("valid") is True and not errors:
        sys.exit(0)
sys.exit(1)
' "$id"
}

# The stable fallback ID from decision 7: 12 hex characters of the SHA-256 of
# the physical project root, with no trailing newline in the hashed input.
expected_fallback_id() {
  local root="$1" digest
  digest="$(printf '%s' "$(realpath -m -- "$root")" | sha256sum | awk '{print $1}')"
  printf 'drafting-local-%s\n' "${digest:0:12}"
}

# A UTC ISO-8601 stamp the given number of days in the past, for staleness.
days_ago_stamp() {
  python3 - "$1" <<'PY'
import datetime
import sys

days = int(sys.argv[1])
stamp = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
print(stamp.strftime("%Y-%m-%dT%H:%M:%SZ"))
PY
}

# The default layout value for each subpath flag.
default_layout_rel() {
  case "$1" in
    docs) printf 'docs\n' ;;
    specs) printf 'openspec/specs\n' ;;
    changes) printf 'openspec/changes\n' ;;
    issues) printf 'issues\n' ;;
    ledger) printf 'ledger\n' ;;
  esac
}

assert_exit() {
  local label="$1" want="$2"
  if [ "$RUN_STATUS" -eq "$want" ]; then
    pass "$label: exit $want"
  else
    bad "$label: exit $want (got $RUN_STATUS)"
  fi
}

# Read a (possibly dotted) key from a JSON file. Booleans print true/false and a
# null prints <null>.
json_field() {
  python3 - "$1" "$2" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    value = json.load(handle)
for key in sys.argv[2].split("."):
    value = value[key]
if isinstance(value, bool):
    print("true" if value else "false")
elif value is None:
    print("<null>")
else:
    print(value)
PY
}

assert_json_field() {
  local label="$1" file="$2" key="$3" want="$4" got
  if ! got="$(json_field "$file" "$key" 2>/dev/null)"; then
    bad "$label: $key=$want (unreadable)"
    return 0
  fi
  if [ "$got" = "$want" ]; then
    pass "$label: $key=$want"
  else
    bad "$label: $key=$want (got '$got')"
  fi
}

# Assert one JSON object with the required keys and value domains.
assert_status_schema() {
  local label="$1" file="$2" detail
  if detail="$(python3 - "$file" 2>&1 <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)
if not isinstance(data, dict):
    raise SystemExit("root is not a JSON object")
required = [
    "source", "mode", "root", "label", "visibility", "layout", "warnings",
    "fallback", "store", "registration", "doctor",
]
missing = [key for key in required if key not in data]
if missing:
    raise SystemExit("missing key(s): %s" % ", ".join(missing))
domains = {
    "source": {"cli", "env", "config", "fallback"},
    "mode": {"remote", "local", "fallback"},
    "label": {"private", "public", "unknown", "local-only"},
    "visibility": {"private", "public", "unknown", "local-only"},
    "registration": {"registered", "unregistered", "stale", "unknown"},
    "doctor": {"healthy", "unhealthy", "unknown"},
}
for key, allowed in domains.items():
    if data[key] not in allowed:
        raise SystemExit("%s=%r is outside its domain" % (key, data[key]))
layout = data["layout"]
if not isinstance(layout, dict):
    raise SystemExit("layout is not an object")
if set(layout) != {"docs", "specs", "changes", "issues", "ledger"}:
    raise SystemExit("layout keys are wrong: %r" % sorted(layout))
for key, value in layout.items():
    if not isinstance(value, str) or not value.startswith("/"):
        raise SystemExit("layout.%s is not an absolute path" % key)
if not isinstance(data["warnings"], list):
    raise SystemExit("warnings is not a list")
if not all(isinstance(item, str) for item in data["warnings"]):
    raise SystemExit("warnings holds a non-string")
fallback = data["fallback"]
if not isinstance(fallback, dict):
    raise SystemExit("fallback is not an object")
if set(fallback) != {"present", "active"}:
    raise SystemExit("fallback keys are wrong: %r" % sorted(fallback))
for key in ("present", "active"):
    if not isinstance(fallback[key], bool):
        raise SystemExit("fallback.%s is not a boolean" % key)
if data["store"] is not None and not isinstance(data["store"], str):
    raise SystemExit("store is not a string or null")
print("ok")
PY
)"; then
    if [ "$detail" = "ok" ]; then
      pass "$label: JSON has the required keys and value domains"
    else
      bad "$label: JSON schema ($detail)"
    fi
  else
    bad "$label: JSON schema ($detail)"
  fi
}

# Source the helper in a subshell, call resolve_drafting, and print the resolved
# globals as KEY=value lines. A nonzero resolve exit leaves stdout empty.
call_resolve() {
  run_capture "$ROOT/resolve.out" "$ROOT/resolve.err" \
    bash -c '
      source "$1"
      shift
      resolve_drafting "$@"
      printf "SOURCE=%s\nMODE=%s\nROOT=%s\nSTORE_ROOT=%s\nSTORE=%s\nOPENSPEC_ROOT=%s\nVISIBILITY=%s\nDOCS=%s\nSPECS=%s\nCHANGES=%s\nISSUES=%s\nLEDGER=%s\n" \
        "$D_SOURCE" "$D_MODE" "$D_ROOT" "${D_STORE_ROOT-}" "$D_STORE" "$D_OPENSPEC_ROOT" \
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

# Registration state for one store ID, read through the CLI only.
registration_state_for() {
  local id="$1" state
  if state="$(openspec store list --json 2>/dev/null | python3 -c '
import json
import os
import sys

identifier = sys.argv[1]
try:
    data = json.load(sys.stdin)
except ValueError:
    print("unknown")
    raise SystemExit(0)
for store in data.get("stores", []):
    if store.get("id") != identifier:
        continue
    root = store.get("root") or ""
    print("registered" if root and os.path.isdir(root) else "stale")
    raise SystemExit(0)
print("unregistered")
' "$id")"; then
    printf '%s\n' "$state"
  else
    printf 'unknown\n'
  fi
}

assert_registration() {
  local label="$1" id="$2" want="$3" got
  got="$(registration_state_for "$id")"
  if [ "$got" = "$want" ]; then
    pass "$label: registration $want"
  else
    bad "$label: registration $want (got '$got')"
  fi
}

# Print the registered root for one store ID, or an empty line when the ID is
# not registered. Read through the CLI only so the isolated registry is the
# single source of truth.
registered_root_for() {
  local id="$1"
  openspec store list --json 2>/dev/null | python3 -c '
import json
import sys

identifier = sys.argv[1]
try:
    data = json.load(sys.stdin)
except ValueError:
    print("")
    raise SystemExit(0)
for store in data.get("stores", []):
    if store.get("id") != identifier:
        continue
    print(store.get("root") or "")
    raise SystemExit(0)
print("")
' "$id" || true
}

assert_registered_root() {
  local label="$1" id="$2" want="$3" got
  got="$(registered_root_for "$id")"
  if [ "$got" = "$want" ]; then
    pass "$label: registered root is $want"
  else
    bad "$label: registered root is $want (got '$got')"
  fi
}

# Fail when any credential shape appears in captured helper output.
assert_no_credentials() {
  local label="$1" text="$2" token="$3" leaked=0
  if printf '%s\n' "$text" | grep -qF -- "$token"; then
    bad "$label: token leaked"
    leaked=1
  fi
  if printf '%s\n' "$text" | grep -qiF -- 'Authorization'; then
    bad "$label: Authorization leaked"
    leaked=1
  fi
  if printf '%s\n' "$text" | grep -qiF -- 'Bearer'; then
    bad "$label: Bearer leaked"
    leaked=1
  fi
  if printf '%s\n' "$text" | grep -qF -- 'user:'; then
    bad "$label: userinfo leaked"
    leaked=1
  fi
  if [ "$leaked" -eq 0 ]; then
    pass "$label: no credential text"
  fi
}

assert_mentions() {
  local label="$1" text="$2" needle="$3"
  if printf '%s\n' "$text" | grep -qiF -- "$needle"; then
    pass "$label: mentions $needle"
  else
    bad "$label: mentions $needle (got '$text')"
  fi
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
  if [ ! -f "$REPO/.devcontainer/host-init.sh" ]; then
    bad "fallback-ignore: .devcontainer/host-init.sh exists"
    return 0
  fi
  if [ ! -f "$REPO/.gitignore" ]; then
    bad "fallback-ignore: .gitignore exists"
    return 0
  fi
  make_host_init_project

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

  # A pre-existing symlink must be left untouched: host-init must not follow it
  # and chmod an outside target, and must not abort.
  new_isolated_root
  make_host_init_project
  local outside="$ROOT/outside"
  mkdir -p "$outside"
  chmod 755 "$outside"
  ln -s "$outside" "$PROJECT/.drafting"
  run_capture "$ROOT/symlink.out" "$ROOT/symlink.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$PROJECT" bash .devcontainer/host-init.sh
  assert_exit "fallback-ignore: symlink .drafting does not abort host-init" 0
  assert_mentions "fallback-ignore: symlink .drafting" "$RUN_STDERR" "symlink"
  if [ -L "$PROJECT/.drafting" ]; then
    pass "fallback-ignore: symlink .drafting is left in place"
  else
    bad "fallback-ignore: symlink .drafting is left in place"
  fi
  if [ "$(readlink "$PROJECT/.drafting" 2>/dev/null || true)" = "$outside" ]; then
    pass "fallback-ignore: symlink .drafting still points at the outside target"
  else
    bad "fallback-ignore: symlink .drafting still points at the outside target"
  fi
  if [ "$(stat -c '%a' "$outside" 2>/dev/null || true)" = "755" ]; then
    pass "fallback-ignore: symlink target keeps mode 755"
  else
    bad "fallback-ignore: symlink target keeps mode 755 (got $(stat -c '%a' "$outside" 2>/dev/null || true))"
  fi
  local symlink_exclude
  symlink_exclude="$(git -C "$PROJECT" rev-parse --git-path info/exclude)"
  case "$symlink_exclude" in
    /*) ;;
    *) symlink_exclude="$PROJECT/$symlink_exclude" ;;
  esac
  if grep -qxF '.drafting/' "$symlink_exclude"; then
    pass "fallback-ignore: symlink .drafting still adds the ignore rules"
  else
    bad "fallback-ignore: symlink .drafting still adds the ignore rules"
  fi

  # A regular file at .drafting must be left untouched and must not abort.
  new_isolated_root
  make_host_init_project
  printf 'keep\n' >"$PROJECT/.drafting"
  chmod 644 "$PROJECT/.drafting"
  run_capture "$ROOT/file.out" "$ROOT/file.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$PROJECT" bash .devcontainer/host-init.sh
  assert_exit "fallback-ignore: file .drafting does not abort host-init" 0
  assert_mentions "fallback-ignore: file .drafting" "$RUN_STDERR" "not a directory"
  if [ -f "$PROJECT/.drafting" ] && [ ! -d "$PROJECT/.drafting" ]; then
    pass "fallback-ignore: file .drafting is left in place"
  else
    bad "fallback-ignore: file .drafting is left in place"
  fi
  if [ "$(stat -c '%a' "$PROJECT/.drafting" 2>/dev/null || true)" = "644" ]; then
    pass "fallback-ignore: file .drafting keeps mode 644"
  else
    bad "fallback-ignore: file .drafting keeps mode 644 (got $(stat -c '%a' "$PROJECT/.drafting" 2>/dev/null || true))"
  fi
  if [ "$(cat "$PROJECT/.drafting" 2>/dev/null || true)" = "keep" ]; then
    pass "fallback-ignore: file .drafting keeps its content"
  else
    bad "fallback-ignore: file .drafting keeps its content"
  fi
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

  # The base is rootless: it has no local OpenSpec root or config, so the
  # disposable store below is the only place the change can land.
  if [ ! -d "$REPO/openspec" ]; then
    pass "store-routing: base has no openspec root"
  else
    bad "store-routing: base has no openspec root"
  fi
  if [ ! -e "$REPO/openspec/config.yaml" ]; then
    pass "store-routing: base has no openspec/config.yaml"
  else
    bad "store-routing: base has no openspec/config.yaml"
  fi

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

  # Archiving leaves no change or archive directory in the rootless base.
  if [ ! -e "$REPO/openspec/changes/archive" ]; then
    pass "store-routing: archive is not created in the base root"
  else
    bad "store-routing: archive is not created in the base root"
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
    printf '%s%s: Bearer %s\n' 'Author' 'ization' "${GH_TOKEN:-}" >&2
    printf 'request failed for credential %s\n' "${GH_TOKEN:-}" >&2
    exit 1
    ;;
  *) printf '{}\n' ;;
esac
EOF
  chmod +x "$fakebin/gh"

  local synthetic_token="ghp_$(printf 'S%.0s' $(seq 1 24))"
  local auth_word="Authorization"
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
  if grep -qF '<--hostname> <github.com>' "$log"; then
    pass "repo-visibility: private pins gh api to the github.com host"
  else
    bad "repo-visibility: private pins gh api to the github.com host"
  fi

  # GitHub Enterprise pair: the request is pinned to the GHE host.
  : >"$log"
  run_capture "$ROOT/ghe.out" "$ROOT/ghe.err" \
    "${base[@]}" FAKE_VIS=private \
    GITHUB_SERVER_URL=https://ghe.example.com \
    GITHUB_API_URL=https://ghe.example.com \
    "$helper" visibility octo/private-repo
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "repo-visibility: GHE private exits 0"
  else
    bad "repo-visibility: GHE private exits 0 (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "private" ]; then
    pass "repo-visibility: GHE private prints exactly private"
  else
    bad "repo-visibility: GHE private prints exactly private (got '$RUN_STDOUT')"
  fi
  check_clean "GHE private" "$ROOT/ghe.out" "$ROOT/ghe.err"
  if grep -qF '<--hostname> <ghe.example.com>' "$log"; then
    pass "repo-visibility: GHE private pins gh api to the GHE host"
  else
    bad "repo-visibility: GHE private pins gh api to the GHE host"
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
    GITHUB_SERVER_URL="$(credential_url user "$synthetic_token" github.com)" \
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
printf '%s\n' '$auth_word: Bearer $synthetic_token' >&2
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
    "version", "mode", "repo", "path", "store", "store_path",
    "openspec_root", "layout", "visibility", "verified_at",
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

for key in ("version", "mode", "repo", "path", "store", "store_path",
            "openspec_root", "visibility", "verified_at"):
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
  for value in VERSION MODE REPO PATH STORE STORE_PATH OPENSPEC_ROOT \
    VISIBILITY VERIFIED_AT DOCS SPECS CHANGES ISSUES LEDGER; do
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
  if [ "$(example_field STORE_PATH)" = "stores/<store-id>" ]; then
    pass "example-config: store_path is the stores/<store-id> placeholder"
  else
    bad "example-config: store_path is the stores/<store-id> placeholder (got '$(example_field STORE_PATH)')"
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

# Write a config whose only variable field is store_path. A JSON encoder keeps
# a control character escaped in the file instead of embedding a raw byte.
write_store_path_config() {
  local cfg="$1" value="$2" root="$3"
  python3 - "$cfg" "$value" "$root" <<'PY'
import json
import sys

cfg, store_path, root = sys.argv[1], sys.argv[2], sys.argv[3]
data = {
    "version": 1,
    "mode": "remote",
    "repo": "cfg-owner/cfg-repo",
    "path": root,
    "store": "cfg-store",
    "store_path": store_path,
    "openspec_root": "openspec",
    "visibility": "private",
    "verified_at": "2026-12-01T00:00:00Z",
}
with open(cfg, "w", encoding="utf-8") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
PY
  chmod 600 "$cfg"
}

assert_store_path_named() {
  local label="$1"
  if printf '%s\n' "$RUN_STDERR" | grep -q 'store_path'; then
    pass "$label: names store_path in stderr"
  else
    bad "$label: names store_path in stderr (got '$RUN_STDERR')"
  fi
}

# A stable description of every entry and type under a tree, so a refusal can be
# proven to have written nothing.
tree_snapshot() {
  find "$1" -mindepth 1 -printf '%P %y\n' | sort
}

case_multi_store_config() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-config: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  mkdir -p "$config_root"

  # A nested store_path resolves the store root under the drafting root while
  # the drafting root itself is unchanged. This runs first: an older helper
  # rejects the new key with exit 2, so the RED names store_path immediately.
  write_store_path_config "$cfg" "stores/a" "$config_root"
  call_resolve
  assert_resolve_status "multi-store-config: nested store_path" 0
  assert_resolve_field "multi-store-config: nested store_path" ROOT "$(realpath -m -- "$config_root")"
  assert_resolve_field "multi-store-config: nested store_path" STORE_ROOT "$(realpath -m -- "$config_root/stores/a")"

  # An absent store_path defaults to the drafting root, so every existing
  # path and layout output is unchanged.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "openspec_root": "openspec",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  call_resolve
  assert_resolve_status "multi-store-config: absent store_path" 0
  assert_resolve_field "multi-store-config: absent store_path" ROOT "$(realpath -m -- "$config_root")"
  assert_resolve_field "multi-store-config: absent store_path" STORE_ROOT "$(realpath -m -- "$config_root")"
  assert_resolve_field "multi-store-config: absent store_path" SPECS openspec/specs
  assert_resolve_field "multi-store-config: absent store_path" CHANGES openspec/changes

  # An explicit "." is identical to an absent key.
  write_store_path_config "$cfg" "." "$config_root"
  call_resolve
  assert_resolve_status "multi-store-config: dot store_path" 0
  assert_resolve_field "multi-store-config: dot store_path" ROOT "$(realpath -m -- "$config_root")"
  assert_resolve_field "multi-store-config: dot store_path" STORE_ROOT "$(realpath -m -- "$config_root")"

  # Each invalid shape exits 2 and names store_path in stderr before any write.
  local value
  for value in "../escape" "/absolute/store" "a/../b" "~" "~/store" "-flag"; do
    write_store_path_config "$cfg" "$value" "$config_root"
    call_resolve
    assert_resolve_status "multi-store-config: store_path '$value'" 2
    assert_store_path_named "multi-store-config: store_path '$value'"
  done

  # A control character and an empty value are refused too.
  write_store_path_config "$cfg" $'stores/\x01bad' "$config_root"
  call_resolve
  assert_resolve_status "multi-store-config: control character" 2
  assert_store_path_named "multi-store-config: control character"

  write_store_path_config "$cfg" "" "$config_root"
  call_resolve
  assert_resolve_status "multi-store-config: empty store_path" 2
  assert_store_path_named "multi-store-config: empty store_path"
}

case_multi_store_invalid() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-invalid: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  local outside="$ROOT/outside"
  mkdir -p "$config_root/stores/a" "$outside"

  # A symlink that stays inside the drafting root is refused. realpath resolves
  # it to stores/a, so only a walk of the raw components catches it.
  ln -s -- "$config_root/stores/a" "$config_root/stores/link"
  write_store_path_config "$cfg" "stores/link" "$config_root"
  local before after
  before="$(tree_snapshot "$config_root")"
  call_resolve
  assert_resolve_status "multi-store-invalid: inside symlink" 2
  assert_store_path_named "multi-store-invalid: inside symlink"
  after="$(tree_snapshot "$config_root")"
  if [ "$after" = "$before" ]; then
    pass "multi-store-invalid: inside symlink writes nothing"
  else
    bad "multi-store-invalid: inside symlink changed the drafting tree"
  fi

  # A symlink whose target is outside the drafting root is refused too.
  ln -s -- "$outside" "$config_root/stores/outside-link"
  write_store_path_config "$cfg" "stores/outside-link" "$config_root"
  before="$(tree_snapshot "$config_root")"
  call_resolve
  assert_resolve_status "multi-store-invalid: outside symlink" 2
  assert_store_path_named "multi-store-invalid: outside symlink"
  after="$(tree_snapshot "$config_root")"
  if [ "$after" = "$before" ]; then
    pass "multi-store-invalid: outside symlink writes nothing"
  else
    bad "multi-store-invalid: outside symlink changed the drafting tree"
  fi

  # A symlink in an intermediate component is refused even when the component
  # after it is a real directory.
  mkdir -p "$config_root/stores/a/child"
  ln -s -- "$config_root/stores/a" "$config_root/stores/link-parent"
  write_store_path_config "$cfg" "stores/link-parent/child" "$config_root"
  call_resolve
  assert_resolve_status "multi-store-invalid: intermediate symlink" 2
  assert_store_path_named "multi-store-invalid: intermediate symlink"

  # The command path refuses it as well, before it can print a store root.
  run_capture "$ROOT/outside.out" "$ROOT/outside.err" \
    "$helper" path --store-root
  assert_exit "multi-store-invalid: outside symlink path --store-root" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-invalid: outside symlink writes nothing to stdout"
  else
    bad "multi-store-invalid: outside symlink writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  # A nested path made only of real directories is still accepted.
  mkdir -p "$config_root/stores/real/deep"
  write_store_path_config "$cfg" "stores/real/deep" "$config_root"
  call_resolve
  assert_resolve_status "multi-store-invalid: real nested path" 0
  assert_resolve_field "multi-store-invalid: real nested path" STORE_ROOT \
    "$(realpath -m -- "$config_root/stores/real/deep")"
}

case_multi_store_path() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-path: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  local store_root="$config_root/stores/a"
  mkdir -p "$store_root/openspec"
  printf 'version: 1\n' >"$store_root/openspec/config.yaml"
  write_store_metadata "$store_root" "cfg-store"

  # Bare `path` keeps printing the drafting root, never the store root.
  write_store_path_config "$cfg" "stores/a" "$config_root"
  run_capture "$ROOT/root.out" "$ROOT/root.err" "$helper" path
  assert_exit "multi-store-path: bare path" 0
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$config_root")" ]; then
    pass "multi-store-path: bare path prints the drafting root"
  else
    bad "multi-store-path: bare path prints the drafting root (got '$RUN_STDOUT')"
  fi

  # --store-root prints the nested store root and nothing else.
  run_capture "$ROOT/store-root.out" "$ROOT/store-root.err" \
    "$helper" path --store-root
  assert_exit "multi-store-path: --store-root" 0
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root")" ]; then
    pass "multi-store-path: --store-root prints the store root"
  else
    bad "multi-store-path: --store-root prints the store root (got '$RUN_STDOUT')"
  fi

  # A missing nested store exits 4 and writes nothing to stdout.
  write_store_path_config "$cfg" "stores/missing" "$config_root"
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" \
    "$helper" path --store-root
  assert_exit "multi-store-path: missing store root" 4
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: missing store root writes nothing to stdout"
  else
    bad "multi-store-path: missing store root writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  # An existing directory that is not an OpenSpec store exits 4, never prints,
  # and writes nothing.
  mkdir -p "$config_root/stores/rootless"
  write_store_path_config "$cfg" "stores/rootless" "$config_root"
  local before after
  before="$(tree_snapshot "$config_root")"
  run_capture "$ROOT/rootless.out" "$ROOT/rootless.err" \
    "$helper" path --store-root
  assert_exit "multi-store-path: rootless store root" 4
  after="$(tree_snapshot "$config_root")"
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: rootless store root writes nothing to stdout"
  else
    bad "multi-store-path: rootless store root writes nothing to stdout (got '$RUN_STDOUT')"
  fi
  if [ "$after" = "$before" ]; then
    pass "multi-store-path: rootless store root writes nothing"
  else
    bad "multi-store-path: rootless store root changed the drafting tree"
  fi
  if [ -n "$RUN_STDERR" ]; then
    pass "multi-store-path: rootless store root explains the refusal"
  else
    bad "multi-store-path: rootless store root printed no diagnostic"
  fi

  # An OpenSpec root without store metadata is not a usable store root either.
  mkdir -p "$config_root/stores/no-metadata/openspec"
  printf 'version: 1\n' >"$config_root/stores/no-metadata/openspec/config.yaml"
  write_store_path_config "$cfg" "stores/no-metadata" "$config_root"
  run_capture "$ROOT/no-metadata.out" "$ROOT/no-metadata.err" \
    "$helper" path --store-root
  assert_exit "multi-store-path: store root without metadata" 4
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: store root without metadata writes nothing to stdout"
  else
    bad "multi-store-path: store root without metadata writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  # One selector only, and --store-path is not a path command option.
  run_capture "$ROOT/multi.out" "$ROOT/multi.err" \
    "$helper" path --store-root --docs
  assert_exit "multi-store-path: --store-root with --docs" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: multiple selectors write nothing to stdout"
  else
    bad "multi-store-path: multiple selectors write nothing to stdout (got '$RUN_STDOUT')"
  fi

  run_capture "$ROOT/store-path.out" "$ROOT/store-path.err" \
    "$helper" path --store-path stores/a
  assert_exit "multi-store-path: path --store-path" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: --store-path writes nothing to stdout"
  else
    bad "multi-store-path: --store-path writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  # --drafting-root is not a path selector; bare `path` already means the root.
  run_capture "$ROOT/drafting-root.out" "$ROOT/drafting-root.err" \
    "$helper" path --drafting-root
  assert_exit "multi-store-path: path --drafting-root" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-path: --drafting-root writes nothing to stdout"
  else
    bad "multi-store-path: --drafting-root writes nothing to stdout (got '$RUN_STDOUT')"
  fi
}

case_multi_store_layout() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-layout: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  local store_root="$config_root/stores/a"
  mkdir -p "$store_root"

  # Every layout path resolves under the nested store root, not the drafting
  # root. Specs first: an older helper prints it under the drafting root.
  write_store_path_config "$cfg" "stores/a" "$config_root"
  local flag rel want
  for flag in specs changes docs issues ledger; do
    rel="$(default_layout_rel "$flag")"
    want="$(realpath -m -- "$store_root/$rel")"
    run_capture "$ROOT/nested-$flag.out" "$ROOT/nested-$flag.err" \
      "$helper" path "--$flag"
    assert_exit "multi-store-layout: nested --$flag" 0
    if [ "$RUN_STDOUT" = "$want" ]; then
      pass "multi-store-layout: nested --$flag prints $rel under the store root"
    else
      bad "multi-store-layout: nested --$flag prints $rel under the store root (got '$RUN_STDOUT', want '$want')"
    fi
  done

  # A layout override resolves under the store root too.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "store_path": "stores/a",
  "openspec_root": "openspec",
  "layout": {
    "docs": "doc",
    "specs": "openspec/specs",
    "changes": "openspec/changes",
    "issues": "issues",
    "ledger": "ledger"
  },
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/override.out" "$ROOT/override.err" \
    "$helper" path --docs
  assert_exit "multi-store-layout: override --docs" 0
  want="$(realpath -m -- "$store_root/doc")"
  if [ "$RUN_STDOUT" = "$want" ]; then
    pass "multi-store-layout: override resolves under the store root"
  else
    bad "multi-store-layout: override resolves under the store root (got '$RUN_STDOUT', want '$want')"
  fi

  # A '..' layout value and an absolute one are config errors.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "store_path": "stores/a",
  "layout": {"docs": "../escape"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/dotdot.out" "$ROOT/dotdot.err" "$helper" path --docs
  assert_exit "multi-store-layout: '..' layout" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-layout: '..' layout writes nothing to stdout"
  else
    bad "multi-store-layout: '..' layout writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "store_path": "stores/a",
  "layout": {"docs": "/tmp/absolute-docs"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/absolute.out" "$ROOT/absolute.err" "$helper" path --docs
  assert_exit "multi-store-layout: absolute layout" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-layout: absolute layout writes nothing to stdout"
  else
    bad "multi-store-layout: absolute layout writes nothing to stdout (got '$RUN_STDOUT')"
  fi

  # A symlink inside the store root that resolves outside it escapes even though
  # it stays inside the drafting root.
  mkdir -p "$config_root/outside"
  ln -s -- "$config_root/outside" "$store_root/docslink"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "store_path": "stores/a",
  "layout": {"docs": "docslink"},
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/symlink.out" "$ROOT/symlink.err" "$helper" path --docs
  assert_exit "multi-store-layout: escaping symlink" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-layout: escaping symlink writes nothing to stdout"
  else
    bad "multi-store-layout: escaping symlink writes nothing to stdout (got '$RUN_STDOUT')"
  fi
  rm -f -- "$store_root/docslink"

  # No store_path leaves every layout path under the drafting root, matching the
  # pre-change output.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "cfg-owner/cfg-repo",
  "path": "$config_root",
  "store": "cfg-store",
  "openspec_root": "openspec",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  for flag in docs specs changes issues ledger; do
    rel="$(default_layout_rel "$flag")"
    want="$(realpath -m -- "$config_root/$rel")"
    run_capture "$ROOT/default-$flag.out" "$ROOT/default-$flag.err" \
      "$helper" path "--$flag"
    assert_exit "multi-store-layout: default --$flag" 0
    if [ "$RUN_STDOUT" = "$want" ]; then
      pass "multi-store-layout: default --$flag is unchanged"
    else
      bad "multi-store-layout: default --$flag is unchanged (got '$RUN_STDOUT', want '$want')"
    fi
  done

  # An explicit "." is byte-identical to an absent store_path.
  write_store_path_config "$cfg" "." "$config_root"
  for flag in docs specs changes issues ledger; do
    rel="$(default_layout_rel "$flag")"
    want="$(realpath -m -- "$config_root/$rel")"
    run_capture "$ROOT/dot-$flag.out" "$ROOT/dot-$flag.err" \
      "$helper" path "--$flag"
    assert_exit "multi-store-layout: dot --$flag" 0
    if [ "$RUN_STDOUT" = "$want" ]; then
      pass "multi-store-layout: dot --$flag is unchanged"
    else
      bad "multi-store-layout: dot --$flag is unchanged (got '$RUN_STDOUT', want '$want')"
    fi
  done
}

case_multi_store_metadata() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-metadata: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/config-root"
  local store_root="$config_root/stores/a"
  mkdir -p "$store_root"
  # The drafting root carries container metadata and the selected nested store
  # carries different metadata. Only the nested metadata may name the store.
  write_store_metadata "$config_root" "container-id"
  write_store_metadata "$store_root" "nested-id"

  # The config names the nested store ID. The drafting root's metadata says
  # container-id, so a helper that cross-checked the drafting root would fail;
  # matching against the store-root metadata proves where the read happens.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "nested-id",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/nested.out" "$ROOT/nested.err" "$helper" path --store
  assert_exit "multi-store-metadata: store-root metadata authority" 0
  if [ "$RUN_STDOUT" = "nested-id" ]; then
    pass "multi-store-metadata: --store prints the nested metadata ID"
  else
    bad "multi-store-metadata: --store prints the nested metadata ID (got '$RUN_STDOUT')"
  fi

  # A config ID that disagrees with the nested metadata is a config error that
  # names both IDs and prints no path.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "other-id",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/mismatch.out" "$ROOT/mismatch.err" "$helper" path --store
  assert_exit "multi-store-metadata: mismatched config ID" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-metadata: mismatch prints no path"
  else
    bad "multi-store-metadata: mismatch prints no path (got '$RUN_STDOUT')"
  fi
  assert_mentions "multi-store-metadata: mismatch names the config ID" \
    "$RUN_STDERR" "other-id"
  assert_mentions "multi-store-metadata: mismatch names the metadata ID" \
    "$RUN_STDERR" "nested-id"

  # The cross-check runs before any output, not only for --store.
  run_capture "$ROOT/mismatch-docs.out" "$ROOT/mismatch-docs.err" \
    "$helper" path --docs
  assert_exit "multi-store-metadata: mismatch before --docs" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-metadata: mismatch before --docs prints no path"
  else
    bad "multi-store-metadata: mismatch before --docs prints no path (got '$RUN_STDOUT')"
  fi

  # The config still has to carry the store ID: store_path does not make it
  # optional, even when the store-root metadata names a store.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/no-store.out" "$ROOT/no-store.err" "$helper" path --store
  assert_exit "multi-store-metadata: missing store ID" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-metadata: missing store ID prints no path"
  else
    bad "multi-store-metadata: missing store ID prints no path (got '$RUN_STDOUT')"
  fi
  assert_mentions "multi-store-metadata: missing store ID names store" \
    "$RUN_STDERR" "missing required key 'store'"

  # Metadata that exists but carries no ID is a config error, not a silent
  # fallback to the config ID.
  local no_id_root="$config_root/stores/no-id"
  mkdir -p "$no_id_root/.openspec-store"
  printf 'version: 1\n' >"$no_id_root/.openspec-store/store.yaml"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "nested-id",
  "store_path": "stores/no-id"
}
JSON
  run_capture "$ROOT/no-id.out" "$ROOT/no-id.err" "$helper" path --store
  assert_exit "multi-store-metadata: metadata without an ID" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "multi-store-metadata: metadata without an ID prints no path"
  else
    bad "multi-store-metadata: metadata without an ID prints no path (got '$RUN_STDOUT')"
  fi
  assert_mentions "multi-store-metadata: metadata without an ID names metadata" \
    "$RUN_STDERR" "store metadata"

  # A root with no metadata at all keeps the legacy behavior: the config ID is
  # printed unchanged.
  local plain_root="$ROOT/plain-root"
  mkdir -p "$plain_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$plain_root",
  "store": "plain-id"
}
JSON
  run_capture "$ROOT/plain.out" "$ROOT/plain.err" "$helper" path --store
  assert_exit "multi-store-metadata: no metadata keeps the config ID" 0
  if [ "$RUN_STDOUT" = "plain-id" ]; then
    pass "multi-store-metadata: no metadata prints the config ID"
  else
    bad "multi-store-metadata: no metadata prints the config ID (got '$RUN_STDOUT')"
  fi

  # A legacy config has no store_path: the drafting root is the store root, so
  # the drafting-root metadata is read as before and the output is unchanged.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "container-id"
}
JSON
  run_capture "$ROOT/legacy.out" "$ROOT/legacy.err" "$helper" path --store
  assert_exit "multi-store-metadata: legacy config" 0
  if [ "$RUN_STDOUT" = "container-id" ]; then
    pass "multi-store-metadata: legacy config reads the drafting-root metadata"
  else
    bad "multi-store-metadata: legacy config reads the drafting-root metadata (got '$RUN_STDOUT')"
  fi
}

case_multi_store_init() {
  new_isolated_root
  if ! make_remote_project; then
    bad "multi-store-init: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # Record every openspec invocation with argument boundaries so the literal
  # store setup --path argument can be pinned.
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "multi-store-init: openspec is installed"
    return 0
  fi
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

  # A nested remote store with --init-store is created at the nested root, not
  # at the clone root, and registered by its absolute realpath.
  make_remote_plain_fixture acme/nested-repo
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/nested.out" "$ROOT/nested.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/nested-repo \
    --store nested-id --store-path stores/a --init-store
  assert_exit "multi-store-init: nested remote --init-store" 0
  local nested_clone nested_store
  nested_clone="$(realpath -m -- "$REPO_ROOT/acme/nested-repo")"
  nested_store="$(realpath -m -- "$nested_clone/stores/a")"
  local setup_path
  setup_path="$(sed -n 's/.*<--path><\([^>]*\)>.*/\1/p' "$ROOT/openspec.log" |
    head -n 1)"
  if [ "$setup_path" = "$nested_store" ] &&
    [ "${setup_path#/}" != "$setup_path" ]; then
    pass "multi-store-init: store setup --path is the absolute store root"
  else
    bad "multi-store-init: store setup --path is the absolute store root (got '$setup_path')"
  fi
  if [ "$RUN_STDOUT" = "$nested_clone" ]; then
    pass "multi-store-init: nested remote prints the drafting root"
  else
    bad "multi-store-init: nested remote prints the drafting root (got '$RUN_STDOUT')"
  fi
  if [ -f "$nested_store/openspec/config.yaml" ]; then
    pass "multi-store-init: nested remote creates the store root"
  else
    bad "multi-store-init: nested remote creates the store root"
  fi
  if [ ! -e "$nested_clone/openspec" ]; then
    pass "multi-store-init: nested remote leaves the clone root rootless"
  else
    bad "multi-store-init: nested remote leaves the clone root rootless"
  fi
  assert_mode "multi-store-init: config is mode 600" "$cfg" 600
  assert_config_value "multi-store-init: config mode" "$cfg" mode remote
  assert_config_value "multi-store-init: config path" "$cfg" path "$nested_clone"
  assert_config_value "multi-store-init: config store" "$cfg" store nested-id
  assert_config_value "multi-store-init: config store_path" "$cfg" store_path stores/a
  assert_registered_root "multi-store-init: nested registration" nested-id "$nested_store"
  if doctor_healthy nested-id; then
    pass "multi-store-init: nested remote doctor is healthy"
  else
    bad "multi-store-init: nested remote doctor is healthy"
  fi

  # A root store with no nested root, without --init-store, exits 1 and writes
  # no config, no registration, and no nested layout.
  make_remote_store_fixture acme/root-only-repo root-id
  rm -f -- "$cfg"
  run_capture "$ROOT/nested-missing.out" "$ROOT/nested-missing.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/root-only-repo \
    --store nested-missing-id --store-path stores/a
  assert_exit "multi-store-init: missing nested without --init-store" 1
  local root_only_clone
  root_only_clone="$(realpath -m -- "$REPO_ROOT/acme/root-only-repo")"
  if [ ! -e "$cfg" ]; then
    pass "multi-store-init: missing nested writes no config"
  else
    bad "multi-store-init: missing nested writes no config"
  fi
  assert_registration "multi-store-init: missing nested is not registered" \
    nested-missing-id unregistered
  if [ ! -e "$root_only_clone/stores" ]; then
    pass "multi-store-init: missing nested creates no nested layout"
  else
    bad "multi-store-init: missing nested creates no nested layout"
  fi

  # An existing rootless nested directory without --init-store exits 1 and
  # leaves its data, the config, and the registry alone.
  local rootless_work
  rootless_work="$(fixture_work_dir acme/init-rootless)"
  mkdir -p "$rootless_work/stores/a"
  printf 'keep\n' >"$rootless_work/stores/a/keep.txt"
  printf 'fixture\n' >"$rootless_work/README.md"
  publish_remote_fixture acme/init-rootless "$rootless_work"
  rm -f -- "$cfg"
  run_capture "$ROOT/rootless-existing.out" "$ROOT/rootless-existing.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/init-rootless \
    --store rootless-id --store-path stores/a
  assert_exit "multi-store-init: rootless existing nested without --init-store" 1
  local rootless_clone
  rootless_clone="$(realpath -m -- "$REPO_ROOT/acme/init-rootless")"
  if [ ! -e "$cfg" ]; then
    pass "multi-store-init: rootless existing nested writes no config"
  else
    bad "multi-store-init: rootless existing nested writes no config"
  fi
  if [ "$(cat "$rootless_clone/stores/a/keep.txt" 2>/dev/null)" = "keep" ] &&
    [ ! -e "$rootless_clone/stores/a/docs" ] &&
    [ ! -e "$rootless_clone/docs" ]; then
    pass "multi-store-init: rootless existing nested keeps its data and writes no layout"
  else
    bad "multi-store-init: rootless existing nested keeps its data and writes no layout"
  fi
  assert_registration "multi-store-init: rootless existing nested is not registered" \
    rootless-id unregistered

  # An existing healthy nested store without --init-store is registered as-is
  # and needs no store setup.
  make_remote_nested_store_fixture acme/init-existing existing-id stores/a
  rm -f -- "$cfg"
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/existing-nested.out" "$ROOT/existing-nested.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/init-existing \
    --store-path stores/a
  assert_exit "multi-store-init: existing healthy nested without --init-store" 0
  local existing_clone existing_store
  existing_clone="$(realpath -m -- "$REPO_ROOT/acme/init-existing")"
  existing_store="$(realpath -m -- "$existing_clone/stores/a")"
  assert_config_value "multi-store-init: existing nested store" "$cfg" store existing-id
  assert_config_value "multi-store-init: existing nested store_path" \
    "$cfg" store_path stores/a
  assert_registered_root "multi-store-init: existing nested registration" \
    existing-id "$existing_store"
  if grep -qF '<setup>' "$ROOT/openspec.log"; then
    bad "multi-store-init: existing nested runs no store setup"
  else
    pass "multi-store-init: existing nested runs no store setup"
  fi

  # The default path is unchanged: a healthy root store is used directly and
  # the config has no store_path key.
  make_remote_store_fixture acme/default-repo default-id
  rm -f -- "$cfg"
  run_capture "$ROOT/default.out" "$ROOT/default.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/default-repo
  assert_exit "multi-store-init: default init" 0
  assert_config_value "multi-store-init: default store" "$cfg" store default-id
  assert_config_key_absent "multi-store-init: default omits store_path" \
    "$cfg" store_path

  # Local mode applies the same nested-root rule: missing without --init-store
  # exits 1, and --init-store creates the nested store and records store_path.
  local local_root="$ROOT/local-nested"
  mkdir -p -- "$local_root"
  rm -f -- "$cfg"
  run_capture "$ROOT/local-missing.out" "$ROOT/local-missing.err" \
    "$helper" init --local "$local_root" --store local-nested-id \
    --store-path stores/a
  assert_exit "multi-store-init: missing local nested without --init-store" 1
  if [ ! -e "$cfg" ] && [ ! -e "$local_root/stores" ]; then
    pass "multi-store-init: missing local nested writes no config or layout"
  else
    bad "multi-store-init: missing local nested writes no config or layout"
  fi
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/local-nested.out" "$ROOT/local-nested.err" \
    "$helper" init --local "$local_root" --store local-nested-id \
    --store-path stores/a --init-store
  assert_exit "multi-store-init: local nested --init-store" 0
  local local_store local_base
  local_base="$(realpath -m -- "$local_root")"
  local_store="$(realpath -m -- "$local_root/stores/a")"
  setup_path="$(sed -n 's/.*<--path><\([^>]*\)>.*/\1/p' "$ROOT/openspec.log" |
    head -n 1)"
  if [ "$setup_path" = "$local_store" ] &&
    [ "${setup_path#/}" != "$setup_path" ]; then
    pass "multi-store-init: local store setup --path is the absolute store root"
  else
    bad "multi-store-init: local store setup --path is the absolute store root (got '$setup_path')"
  fi
  if [ "$RUN_STDOUT" = "$local_base" ]; then
    pass "multi-store-init: local nested prints the drafting root"
  else
    bad "multi-store-init: local nested prints the drafting root (got '$RUN_STDOUT')"
  fi
  if [ -f "$local_store/openspec/config.yaml" ]; then
    pass "multi-store-init: local nested creates the store root"
  else
    bad "multi-store-init: local nested creates the store root"
  fi
  assert_config_value "multi-store-init: local config mode" "$cfg" mode local
  assert_config_value "multi-store-init: local config path" "$cfg" path "$local_base"
  assert_config_value "multi-store-init: local config store" "$cfg" store local-nested-id
  assert_config_value "multi-store-init: local config store_path" "$cfg" store_path stores/a
  assert_config_value "multi-store-init: local config visibility" "$cfg" visibility local-only
  assert_registered_root "multi-store-init: local nested registration" \
    local-nested-id "$local_store"
  if doctor_healthy local-nested-id; then
    pass "multi-store-init: local nested doctor is healthy"
  else
    bad "multi-store-init: local nested doctor is healthy"
  fi

  # --store-path is validated like the config value: an absolute path and a
  # '..' escape are validation errors that write nothing. The diagnostics name
  # store_path, so an older helper that only rejects the unknown option fails
  # these assertions.
  make_remote_plain_fixture acme/store-path-repo
  local invalid_clone
  invalid_clone="$(realpath -m -- "$REPO_ROOT/acme/store-path-repo")"
  rm -f -- "$cfg"
  run_capture "$ROOT/store-path-absolute.out" "$ROOT/store-path-absolute.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/store-path-repo \
    --store nested-id --store-path /absolute/store
  assert_exit "multi-store-init: absolute --store-path" 2
  if printf '%s\n' "$RUN_STDERR" | grep -qF "store_path"; then
    pass "multi-store-init: absolute --store-path names store_path"
  else
    bad "multi-store-init: absolute --store-path names store_path (got '$RUN_STDERR')"
  fi
  if [ ! -e "$cfg" ] && [ ! -e "$invalid_clone" ]; then
    pass "multi-store-init: absolute --store-path writes no config or root"
  else
    bad "multi-store-init: absolute --store-path writes no config or root"
  fi
  run_capture "$ROOT/store-path-dotdot.out" "$ROOT/store-path-dotdot.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/store-path-repo \
    --store nested-id --store-path stores/../escape
  assert_exit "multi-store-init: escaping --store-path" 2
  if printf '%s\n' "$RUN_STDERR" | grep -qF "store_path"; then
    pass "multi-store-init: escaping --store-path names store_path"
  else
    bad "multi-store-init: escaping --store-path names store_path (got '$RUN_STDERR')"
  fi
  if [ ! -e "$cfg" ] && [ ! -e "$invalid_clone" ]; then
    pass "multi-store-init: escaping --store-path writes no config or root"
  else
    bad "multi-store-init: escaping --store-path writes no config or root"
  fi

  # A symlinked store-path component is refused before any setup or config.
  local link_root="$ROOT/local-link"
  mkdir -p -- "$link_root/stores" "$ROOT/link-outside"
  ln -s -- "$ROOT/link-outside" "$link_root/stores/a"
  rm -f -- "$cfg"
  run_capture "$ROOT/store-path-symlink.out" "$ROOT/store-path-symlink.err" \
    "$helper" init --local "$link_root" --store link-id \
    --store-path stores/a --init-store
  assert_exit "multi-store-init: symlinked --store-path" 2
  if [ ! -e "$cfg" ]; then
    pass "multi-store-init: symlinked --store-path writes no config"
  else
    bad "multi-store-init: symlinked --store-path writes no config"
  fi
}

case_multi_store_ensure() {
  new_isolated_root
  if ! make_remote_project; then
    bad "multi-store-ensure: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local registry="$XDG_DATA_HOME/openspec/stores/registry.yaml"
  local clone_root store_root config_before registry_before tree_before tree_after

  # A clone with a healthy nested store is preflighted, registered at the store
  # root, and given the layout only there. A second run changes nothing.
  make_remote_nested_store_fixture acme/ensure-nested ensure-nested-id stores/a
  clone_root="$(clone_remote_fixture acme/ensure-nested)"
  store_root="$(realpath -m -- "$clone_root/stores/a")"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-nested",
  "path": "$clone_root",
  "store": "ensure-nested-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/ensure-nested.out" "$ROOT/ensure-nested.err" "$helper" ensure
  assert_exit "multi-store-ensure: healthy nested store" 0
  if [ "$RUN_STDOUT" = "$clone_root" ]; then
    pass "multi-store-ensure: prints the drafting root"
  else
    bad "multi-store-ensure: prints the drafting root (got '$RUN_STDOUT')"
  fi
  local dir
  for dir in docs openspec/specs openspec/changes issues ledger; do
    if [ -d "$store_root/$dir" ]; then
      pass "multi-store-ensure: creates nested $dir"
    else
      bad "multi-store-ensure: creates nested $dir"
    fi
  done
  for dir in docs issues ledger openspec; do
    if [ ! -e "$clone_root/$dir" ]; then
      pass "multi-store-ensure: container root has no $dir"
    else
      bad "multi-store-ensure: container root has no $dir"
    fi
  done
  assert_registered_root "multi-store-ensure: nested registration" \
    ensure-nested-id "$store_root"
  if doctor_healthy ensure-nested-id; then
    pass "multi-store-ensure: nested store doctor is healthy"
  else
    bad "multi-store-ensure: nested store doctor is healthy"
  fi
  tree_before="$(find "$clone_root" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  run_capture "$ROOT/ensure-nested2.out" "$ROOT/ensure-nested2.err" \
    "$helper" ensure
  assert_exit "multi-store-ensure: second nested run is idempotent" 0
  tree_after="$(find "$clone_root" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  if [ "$tree_before" = "$tree_after" ]; then
    pass "multi-store-ensure: second nested run creates nothing new"
  else
    bad "multi-store-ensure: second nested run creates nothing new"
  fi

  # A clone with only a root store and no stores/a exits 1 before registering or
  # writing layout. The registry and config stay byte-identical.
  make_remote_store_fixture acme/ensure-root-only missing-ensure-id
  local root_only_root
  root_only_root="$(clone_remote_fixture acme/ensure-root-only)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-root-only",
  "path": "$root_only_root",
  "store": "missing-ensure-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  run_capture "$ROOT/ensure-root-only.out" "$ROOT/ensure-root-only.err" \
    "$helper" ensure
  assert_exit "multi-store-ensure: missing nested store" 1
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "multi-store-ensure: missing nested store leaves config and registry"
  else
    bad "multi-store-ensure: missing nested store leaves config and registry"
  fi
  if [ ! -e "$root_only_root/stores/a" ] && [ ! -e "$root_only_root/docs" ] &&
    [ ! -e "$root_only_root/issues" ] && [ ! -e "$root_only_root/ledger" ]; then
    pass "multi-store-ensure: missing nested store writes no layout"
  else
    bad "multi-store-ensure: missing nested store writes no layout"
  fi
  assert_registration "multi-store-ensure: missing nested store is not registered" \
    missing-ensure-id unregistered

  # A non-empty non-store directory at the store root exits 1 and writes nothing.
  make_remote_store_fixture acme/ensure-nonstore ensure-nonstore-id
  local nonstore_root
  nonstore_root="$(clone_remote_fixture acme/ensure-nonstore)"
  mkdir -p "$nonstore_root/stores/a"
  printf 'not a store\n' >"$nonstore_root/stores/a/keep.txt"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-nonstore",
  "path": "$nonstore_root",
  "store": "ensure-nonstore-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  run_capture "$ROOT/ensure-nonstore.out" "$ROOT/ensure-nonstore.err" \
    "$helper" ensure
  assert_exit "multi-store-ensure: non-store nested directory" 1
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "multi-store-ensure: non-store directory leaves config and registry"
  else
    bad "multi-store-ensure: non-store directory leaves config and registry"
  fi
  if [ "$(cat "$nonstore_root/stores/a/keep.txt" 2>/dev/null)" = "not a store" ] &&
    [ ! -e "$nonstore_root/stores/a/docs" ] &&
    [ ! -e "$nonstore_root/docs" ]; then
    pass "multi-store-ensure: non-store directory keeps its data and writes no layout"
  else
    bad "multi-store-ensure: non-store directory keeps its data and writes no layout"
  fi
  assert_registration "multi-store-ensure: non-store directory is not registered" \
    ensure-nonstore-id unregistered

  # A config ID that disagrees with the nested metadata exits 2 and writes
  # nothing.
  make_remote_nested_store_fixture acme/ensure-mismatch meta-ensure-id stores/a
  local mismatch_root
  mismatch_root="$(clone_remote_fixture acme/ensure-mismatch)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-mismatch",
  "path": "$mismatch_root",
  "store": "other-ensure-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  run_capture "$ROOT/ensure-mismatch.out" "$ROOT/ensure-mismatch.err" \
    "$helper" ensure
  assert_exit "multi-store-ensure: config and metadata disagree" 2
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "multi-store-ensure: mismatch leaves config and registry"
  else
    bad "multi-store-ensure: mismatch leaves config and registry"
  fi
  if [ ! -e "$mismatch_root/stores/a/docs" ] &&
    [ ! -e "$mismatch_root/docs" ]; then
    pass "multi-store-ensure: mismatch writes no layout"
  else
    bad "multi-store-ensure: mismatch writes no layout"
  fi
  assert_registration "multi-store-ensure: mismatch is not registered" \
    other-ensure-id unregistered

  # DRAFTING_REPO selecting the same repository must still refuse a config ID
  # that disagrees with the nested metadata. The clone does not exist yet, so the
  # mismatch only appears after the body clones and reads the metadata.
  make_remote_nested_store_fixture acme/ensure-env-mismatch meta-env-id stores/a
  local env_mismatch_root="$REPO_ROOT/acme/ensure-env-mismatch"
  rm -rf -- "$env_mismatch_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-env-mismatch",
  "path": "$env_mismatch_root",
  "store": "cfg-env-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  run_capture "$ROOT/ensure-env-mismatch.out" \
    "$ROOT/ensure-env-mismatch.err" \
    env DRAFTING_REPO=acme/ensure-env-mismatch "$helper" ensure
  assert_exit "multi-store-ensure: env-selected config and metadata disagree" 2
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "multi-store-ensure: env-selected mismatch leaves config and registry"
  else
    bad "multi-store-ensure: env-selected mismatch leaves config and registry"
  fi
  if [ ! -e "$env_mismatch_root/stores/a/docs" ] &&
    [ ! -e "$env_mismatch_root/stores/a/issues" ] &&
    [ ! -e "$env_mismatch_root/stores/a/ledger" ]; then
    pass "multi-store-ensure: env-selected mismatch writes no layout"
  else
    bad "multi-store-ensure: env-selected mismatch writes no layout"
  fi
  assert_registration "multi-store-ensure: env-selected mismatch is not registered" \
    meta-env-id unregistered

  # DRAFTING_REPO selecting a different repository does not use the config store
  # ID; the clone metadata derives it and the run succeeds.
  make_remote_nested_store_fixture acme/ensure-env-ok env-ok-id stores/a
  local env_ok_root="$REPO_ROOT/acme/ensure-env-ok"
  rm -rf -- "$env_ok_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/other-repo",
  "path": "$env_ok_root",
  "store": "stale-config-id",
  "store_path": "stores/a",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/ensure-env-ok.out" "$ROOT/ensure-env-ok.err" \
    env DRAFTING_REPO=acme/ensure-env-ok STUB_VISIBILITY=private "$helper" ensure
  assert_exit "multi-store-ensure: env-selected different repo succeeds" 0
  assert_registered_root "multi-store-ensure: env-selected different repo derives ID" \
    env-ok-id "$env_ok_root/stores/a"

  # The legacy "." path is unchanged: the clone root itself is registered and
  # receives the layout.
  make_remote_store_fixture acme/ensure-default default-ensure-id
  local default_root
  default_root="$(clone_remote_fixture acme/ensure-default)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-default",
  "path": "$default_root",
  "store": "default-ensure-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/ensure-default.out" "$ROOT/ensure-default.err" "$helper" ensure
  assert_exit "multi-store-ensure: default path" 0
  if [ "$RUN_STDOUT" = "$default_root" ] && [ -d "$default_root/docs" ] &&
    [ -d "$default_root/issues" ] && [ -d "$default_root/ledger" ]; then
    pass "multi-store-ensure: default path registers and materializes the root"
  else
    bad "multi-store-ensure: default path registers and materializes the root"
  fi
  assert_registered_root "multi-store-ensure: default registration" \
    default-ensure-id "$default_root"
}

case_local_mode() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "local-mode: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "local-mode: openspec is installed"
    return 0
  fi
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
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # A local path supplied without --local is a usage error, not a source.
  mkdir -p "$ROOT/positional"
  run_capture "$ROOT/no-flag.out" "$ROOT/no-flag.err" \
    "$helper" init "$ROOT/positional"
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-mode: path without --local exits 2"
  else
    bad "local-mode: path without --local exits 2 (got $RUN_STATUS)"
  fi
  if [ ! -e "$cfg" ]; then
    pass "local-mode: path without --local writes no config"
  else
    bad "local-mode: path without --local writes no config"
  fi

  # A relative path is refused.
  mkdir -p "$ROOT/relative-dir"
  run_capture "$ROOT/relative.out" "$ROOT/relative.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$ROOT" "$helper" init --local relative-dir
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-mode: relative path exits 2"
  else
    bad "local-mode: relative path exits 2 (got $RUN_STATUS)"
  fi

  # A symlink to a real directory is refused.
  mkdir -p "$ROOT/link-target"
  ln -s "$ROOT/link-target" "$ROOT/link"
  run_capture "$ROOT/symlink.out" "$ROOT/symlink.err" \
    "$helper" init --local "$ROOT/link"
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-mode: symlink path exits 2"
  else
    bad "local-mode: symlink path exits 2 (got $RUN_STATUS)"
  fi

  # A missing path is a usage error up front.
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" \
    "$helper" init --local "$ROOT/does-not-exist"
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-mode: missing path exits 2"
  else
    bad "local-mode: missing path exits 2 (got $RUN_STATUS)"
  fi

  # An empty non-OpenSpec directory needs explicit --init-store.
  local empty="$ROOT/empty-local"
  mkdir -p "$empty"
  run_capture "$ROOT/empty.out" "$ROOT/empty.err" \
    "$helper" init --local "$empty"
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "local-mode: empty non-OpenSpec without --init-store exits 1"
  else
    bad "local-mode: empty non-OpenSpec without --init-store exits 1 (got $RUN_STATUS)"
  fi
  if [ ! -e "$cfg" ]; then
    pass "local-mode: empty non-OpenSpec writes no config"
  else
    bad "local-mode: empty non-OpenSpec writes no config"
  fi

  # With --init-store the empty directory becomes a registered local store.
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/init-store.out" "$ROOT/init-store.err" \
    "$helper" init --local "$empty" --init-store
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-mode: --init-store succeeds"
  else
    bad "local-mode: --init-store succeeds (got $RUN_STATUS)"
  fi
  local expected_root
  expected_root="$(realpath -m -- "$empty")"
  if [ "$RUN_STDOUT" = "$expected_root" ]; then
    pass "local-mode: success prints the resolved root on stdout"
  else
    bad "local-mode: success prints the resolved root on stdout (got '$RUN_STDOUT')"
  fi
  if grep -qF '<init>' "$ROOT/openspec.log"; then
    pass "local-mode: --init-store runs openspec init"
  else
    bad "local-mode: --init-store runs openspec init"
  fi
  if [ -f "$cfg" ]; then
    pass "local-mode: --init-store writes a config"
  else
    bad "local-mode: --init-store writes a config"
  fi
  assert_mode "local-mode: config is mode 600" "$cfg" 600
  assert_config_value "local-mode: config version" "$cfg" version 1
  assert_config_value "local-mode: config mode" "$cfg" mode local
  assert_config_value "local-mode: config path" "$cfg" path "$expected_root"
  assert_config_value "local-mode: config store" "$cfg" store empty-local
  assert_config_value "local-mode: config openspec_root" "$cfg" openspec_root openspec
  assert_config_value "local-mode: config visibility" "$cfg" visibility local-only
  assert_config_key_absent "local-mode: config has no repo" "$cfg" repo
  if [ -f "$empty/.openspec-store/store.yaml" ]; then
    pass "local-mode: --init-store writes store metadata"
  else
    bad "local-mode: --init-store writes store metadata"
  fi
  if doctor_healthy empty-local; then
    pass "local-mode: --init-store doctor is healthy"
  else
    bad "local-mode: --init-store doctor is healthy"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'local-only'; then
    pass "local-mode: success labels the store local-only"
  else
    bad "local-mode: success labels the store local-only"
  fi

  # A non-empty non-OpenSpec directory is refused, even with --init-store, and
  # its data is preserved.
  local nonempty="$ROOT/nonempty-local"
  mkdir -p "$nonempty"
  printf 'keep me\n' >"$nonempty/keep.txt"
  rm -f -- "$cfg"
  run_capture "$ROOT/nonempty.out" "$ROOT/nonempty.err" \
    "$helper" init --local "$nonempty" --init-store
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "local-mode: non-empty non-OpenSpec exits 1"
  else
    bad "local-mode: non-empty non-OpenSpec exits 1 (got $RUN_STATUS)"
  fi
  if [ ! -e "$cfg" ]; then
    pass "local-mode: non-empty non-OpenSpec writes no config"
  else
    bad "local-mode: non-empty non-OpenSpec writes no config"
  fi
  if [ -f "$nonempty/keep.txt" ] &&
    [ "$(cat "$nonempty/keep.txt")" = "keep me" ]; then
    pass "local-mode: non-empty data is preserved"
  else
    bad "local-mode: non-empty data is preserved"
  fi

  # A healthy existing OpenSpec root is registered without running init again.
  local healthy="$ROOT/healthy-local"
  "$real_openspec" init --tools none --no-animation "$healthy" >/dev/null 2>&1
  local healthy_config_before
  healthy_config_before="$(sha256sum "$healthy/openspec/config.yaml" | awk '{print $1}')"
  : >"$ROOT/openspec.log"
  run_capture "$ROOT/healthy.out" "$ROOT/healthy.err" \
    "$helper" init --local "$healthy" --store healthy-id
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-mode: healthy existing root registers"
  else
    bad "local-mode: healthy existing root registers (got $RUN_STATUS)"
  fi
  if grep -qF '<init>' "$ROOT/openspec.log"; then
    bad "local-mode: healthy existing root runs no openspec init"
  else
    pass "local-mode: healthy existing root runs no openspec init"
  fi
  if [ "$healthy_config_before" = \
    "$(sha256sum "$healthy/openspec/config.yaml" | awk '{print $1}')" ]; then
    pass "local-mode: healthy existing root is left intact"
  else
    bad "local-mode: healthy existing root is left intact"
  fi
  assert_config_value "local-mode: healthy root config store" "$cfg" store healthy-id
  if [ -f "$healthy/.openspec-store/store.yaml" ]; then
    pass "local-mode: healthy existing root gains store metadata"
  else
    bad "local-mode: healthy existing root gains store metadata"
  fi
  if doctor_healthy healthy-id; then
    pass "local-mode: healthy existing root doctor is healthy"
  else
    bad "local-mode: healthy existing root doctor is healthy"
  fi
}

case_local_register() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "local-register: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "local-register: openspec is installed"
    return 0
  fi
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # Path metadata is authoritative over the basename when --store is absent.
  local meta_root="$ROOT/meta-root"
  run_capture "$ROOT/meta-setup.out" "$ROOT/meta-setup.err" \
    "$real_openspec" store setup meta-id --path "$meta_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "local-register: metadata fixture setup succeeds (got $RUN_STATUS)"
    return 0
  fi
  run_capture "$ROOT/meta-unregister.out" "$ROOT/meta-unregister.err" \
    "$real_openspec" store unregister meta-id --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "local-register: metadata fixture unregisters (got $RUN_STATUS)"
    return 0
  fi
  run_capture "$ROOT/meta.out" "$ROOT/meta.err" \
    "$helper" init --local "$meta_root"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-register: unregistered healthy root registers"
  else
    bad "local-register: unregistered healthy root registers (got $RUN_STATUS)"
  fi
  assert_config_value "local-register: metadata ID wins" "$cfg" store meta-id
  if doctor_healthy meta-id; then
    pass "local-register: metadata ID doctor is healthy"
  else
    bad "local-register: metadata ID doctor is healthy"
  fi

  # An explicit --store ID works on a metadata-free healthy root.
  local plain="$ROOT/plain-root"
  "$real_openspec" init --tools none --no-animation "$plain" >/dev/null 2>&1
  run_capture "$ROOT/plain.out" "$ROOT/plain.err" \
    "$helper" init --local "$plain" --store cli-id
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-register: --store succeeds on a metadata-free root"
  else
    bad "local-register: --store succeeds on a metadata-free root (got $RUN_STATUS)"
  fi
  assert_config_value "local-register: --store ID is written" "$cfg" store cli-id
  if grep -q '^id: cli-id$' "$plain/.openspec-store/store.yaml" 2>/dev/null; then
    pass "local-register: --store ID is written to metadata"
  else
    bad "local-register: --store ID is written to metadata"
  fi
  if doctor_healthy cli-id; then
    pass "local-register: --store ID doctor is healthy"
  else
    bad "local-register: --store ID doctor is healthy"
  fi

  # A duplicate ID registered at another path exits 1 and writes no config.
  local dup_a="$ROOT/duplicate-a"
  run_capture "$ROOT/dup-a.out" "$ROOT/dup-a.err" \
    "$real_openspec" store setup dup-id --path "$dup_a" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "local-register: duplicate fixture setup succeeds (got $RUN_STATUS)"
    return 0
  fi
  local dup_b="$ROOT/duplicate-b"
  "$real_openspec" init --tools none --no-animation "$dup_b" >/dev/null 2>&1
  rm -f -- "$cfg"
  run_capture "$ROOT/dup.out" "$ROOT/dup.err" \
    "$helper" init --local "$dup_b" --store dup-id
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "local-register: duplicate ID at another path exits 1"
  else
    bad "local-register: duplicate ID at another path exits 1 (got $RUN_STATUS)"
  fi
  if [ ! -e "$cfg" ]; then
    pass "local-register: duplicate ID writes no config"
  else
    bad "local-register: duplicate ID writes no config"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qF "$dup_a"; then
    pass "local-register: duplicate error names the existing path"
  else
    bad "local-register: duplicate error names the existing path"
  fi

  # A metadata-free healthy root with no --store uses the validated basename.
  local basename_root="$ROOT/plain-basename"
  "$real_openspec" init --tools none --no-animation "$basename_root" >/dev/null 2>&1
  run_capture "$ROOT/basename.out" "$ROOT/basename.err" \
    "$helper" init --local "$basename_root"
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-register: basename ID succeeds"
  else
    bad "local-register: basename ID succeeds (got $RUN_STATUS)"
  fi
  assert_config_value "local-register: basename ID is used" "$cfg" store plain-basename
  if doctor_healthy plain-basename; then
    pass "local-register: basename ID doctor is healthy"
  else
    bad "local-register: basename ID doctor is healthy"
  fi
}

case_local_fallback() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "local-fallback: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "local-fallback: openspec is installed"
    return 0
  fi
  local fallback="$PROJECT/.drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local expected_id
  expected_id="$(expected_fallback_id "$PROJECT")"

  # A first use-local creates the fallback store and the local config.
  run_capture "$ROOT/use.out" "$ROOT/use.err" "$helper" use-local
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-fallback: use-local succeeds"
  else
    bad "local-fallback: use-local succeeds (got $RUN_STATUS)"
  fi
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$fallback")" ]; then
    pass "local-fallback: use-local prints the fallback root on stdout"
  else
    bad "local-fallback: use-local prints the fallback root on stdout (got '$RUN_STDOUT')"
  fi
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "local-fallback: warning mentions $word"
    else
      bad "local-fallback: warning mentions $word"
    fi
  done
  if [ -d "$fallback" ]; then
    pass "local-fallback: use-local creates .drafting"
  else
    bad "local-fallback: use-local creates .drafting"
  fi
  assert_mode "local-fallback: fallback is mode 700" "$fallback" 700
  if [ -f "$fallback/openspec/config.yaml" ]; then
    pass "local-fallback: fallback has an OpenSpec root"
  else
    bad "local-fallback: fallback has an OpenSpec root"
  fi
  if [ -f "$cfg" ]; then
    pass "local-fallback: use-local writes a config"
  else
    bad "local-fallback: use-local writes a config"
  fi
  assert_mode "local-fallback: config is mode 600" "$cfg" 600
  assert_config_value "local-fallback: config version" "$cfg" version 1
  assert_config_value "local-fallback: config mode" "$cfg" mode local
  assert_config_value "local-fallback: config path" "$cfg" path "$(realpath -m -- "$fallback")"
  assert_config_value "local-fallback: config store" "$cfg" store "$expected_id"
  assert_config_value "local-fallback: config openspec_root" "$cfg" openspec_root openspec
  assert_config_value "local-fallback: config visibility" "$cfg" visibility local-only
  assert_config_key_absent "local-fallback: config has no repo" "$cfg" repo
  if printf '%s\n' "$expected_id" | grep -Eqx 'drafting-local-[0-9a-f]{12}'; then
    pass "local-fallback: store ID matches the stable pattern"
  else
    bad "local-fallback: store ID matches the stable pattern (got '$expected_id')"
  fi
  if grep -qx "id: $expected_id" \
    "$fallback/.openspec-store/store.yaml" 2>/dev/null; then
    pass "local-fallback: metadata carries the stable ID"
  else
    bad "local-fallback: metadata carries the stable ID"
  fi
  if doctor_healthy "$expected_id"; then
    pass "local-fallback: fallback doctor is healthy"
  else
    bad "local-fallback: fallback doctor is healthy"
  fi

  # A second run is idempotent and keeps the same store ID.
  run_capture "$ROOT/use2.out" "$ROOT/use2.err" "$helper" use-local
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-fallback: second use-local is idempotent"
  else
    bad "local-fallback: second use-local is idempotent (got $RUN_STATUS)"
  fi
  assert_config_value "local-fallback: second run keeps the store ID" \
    "$cfg" store "$expected_id"
  if doctor_healthy "$expected_id"; then
    pass "local-fallback: second run doctor is healthy"
  else
    bad "local-fallback: second run doctor is healthy"
  fi

  # A subdirectory invocation anchors the fallback at the helper's project.
  local project2="$ROOT/project2"
  if ! make_git_project "$project2" 1; then
    bad "local-fallback: second project fixture is created"
    return 0
  fi
  mkdir -p "$project2/sub/dir"
  run_capture "$ROOT/sub.out" "$ROOT/sub.err" \
    bash -c 'cd -- "$1" && shift && exec "$@"' _ \
    "$project2/sub/dir" "$project2/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-fallback: subdirectory invocation succeeds"
  else
    bad "local-fallback: subdirectory invocation succeeds (got $RUN_STATUS)"
  fi
  if [ -d "$project2/.drafting" ]; then
    pass "local-fallback: subdirectory invocation creates the project fallback"
  else
    bad "local-fallback: subdirectory invocation creates the project fallback"
  fi
  assert_mode "local-fallback: project fallback is mode 700" \
    "$project2/.drafting" 700
  if [ ! -e "$project2/sub/dir/.drafting" ]; then
    pass "local-fallback: subdirectory invocation creates no subdirectory fallback"
  else
    bad "local-fallback: subdirectory invocation creates no subdirectory fallback"
  fi
  assert_mode "local-fallback: second project config is mode 600" \
    "$project2/.devcontainer/drafting.json" 600
  assert_config_value "local-fallback: second project store ID" \
    "$project2/.devcontainer/drafting.json" store "$(expected_fallback_id "$project2")"

  # A failed ignore check exits 1 before any store setup or write.
  local project3="$ROOT/project3"
  if ! make_git_project "$project3" 0; then
    bad "local-fallback: unignored project fixture is created"
    return 0
  fi
  local fakebin="$ROOT/fakebin"
  mkdir -p "$fakebin"
  cat >"$fakebin/openspec" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf '2.1.1\n'
  exit 0
fi
if [ "${1:-}" = "store" ] && [ "${2:-}" = "list" ]; then
  printf '{"stores":[],"status":[]}\n'
  exit 0
fi
if [ "${1:-}" = "store" ] && [ "${2:-}" = "doctor" ]; then
  printf '{"stores":[],"status":[]}\n'
  exit 0
fi
for arg in "$@"; do printf '<%s>' "$arg"; done >>"${FAKE_LOG:?}"
printf '\n' >>"${FAKE_LOG:?}"
exit 1
EOF
  chmod +x "$fakebin/openspec"
  local fake_log="$ROOT/fake.log"
  : >"$fake_log"
  run_capture "$ROOT/ignored.out" "$ROOT/ignored.err" \
    env PATH="$fakebin:$PATH" FAKE_LOG="$fake_log" \
    "$project3/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "local-fallback: unignored fallback exits 1"
  else
    bad "local-fallback: unignored fallback exits 1 (got $RUN_STATUS)"
  fi
  if [ ! -e "$project3/.drafting" ]; then
    pass "local-fallback: unignored fallback creates no .drafting"
  else
    bad "local-fallback: unignored fallback creates no .drafting"
  fi
  if [ ! -e "$project3/.devcontainer/drafting.json" ]; then
    pass "local-fallback: unignored fallback writes no config"
  else
    bad "local-fallback: unignored fallback writes no config"
  fi
  if [ ! -s "$fake_log" ]; then
    pass "local-fallback: unignored fallback runs no store setup"
  else
    bad "local-fallback: unignored fallback runs no store setup"
  fi

  # Existing non-store data is preserved and setup is refused.
  local project4="$ROOT/project4"
  if ! make_git_project "$project4" 1; then
    bad "local-fallback: data project fixture is created"
    return 0
  fi
  mkdir -p "$project4/.drafting"
  printf 'precious\n' >"$project4/.drafting/keep.txt"
  run_capture "$ROOT/data.out" "$ROOT/data.err" \
    "$project4/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 1 ]; then
    pass "local-fallback: existing non-store data exits 1"
  else
    bad "local-fallback: existing non-store data exits 1 (got $RUN_STATUS)"
  fi
  if [ -f "$project4/.drafting/keep.txt" ] &&
    [ "$(cat "$project4/.drafting/keep.txt")" = "precious" ]; then
    pass "local-fallback: existing data is preserved"
  else
    bad "local-fallback: existing data is preserved"
  fi
  if [ ! -e "$project4/.devcontainer/drafting.json" ]; then
    pass "local-fallback: existing data writes no config"
  else
    bad "local-fallback: existing data writes no config"
  fi

  # An existing empty .drafting is repaired to mode 700 and materialized.
  local project5="$ROOT/project5"
  if ! make_git_project "$project5" 1; then
    bad "local-fallback: empty project fixture is created"
    return 0
  fi
  mkdir -p "$project5/.drafting"
  chmod 755 "$project5/.drafting"
  run_capture "$ROOT/empty.out" "$ROOT/empty.err" \
    "$project5/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-fallback: existing empty fallback is materialized"
  else
    bad "local-fallback: existing empty fallback is materialized (got $RUN_STATUS)"
  fi
  assert_mode "local-fallback: repaired fallback is mode 700" \
    "$project5/.drafting" 700
  if doctor_healthy "$(expected_fallback_id "$project5")"; then
    pass "local-fallback: repaired fallback doctor is healthy"
  else
    bad "local-fallback: repaired fallback doctor is healthy"
  fi

  # F1: a directory at the config target is a config error. It must not be
  # replaced, nested into, or leave a temp residue.
  local project6="$ROOT/project6"
  if ! make_git_project "$project6" 1; then
    bad "local-fallback: directory config fixture is created"
    return 0
  fi
  mkdir -p "$project6/.devcontainer/drafting.json"
  run_capture "$ROOT/dir-target.out" "$ROOT/dir-target.err" \
    "$project6/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-fallback: directory config target exits 2"
  else
    bad "local-fallback: directory config target exits 2 (got $RUN_STATUS)"
  fi
  if [ -d "$project6/.devcontainer/drafting.json" ]; then
    pass "local-fallback: directory config target is left in place"
  else
    bad "local-fallback: directory config target is left in place"
  fi
  if [ -z "$(find "$project6/.devcontainer/drafting.json" \
    -mindepth 1 -print -quit)" ]; then
    pass "local-fallback: directory config target holds no nested temp file"
  else
    bad "local-fallback: directory config target holds no nested temp file"
  fi
  if [ -z "$(find "$project6/.devcontainer" -maxdepth 1 \
    -name '.drafting.json.*' -print -quit)" ]; then
    pass "local-fallback: directory config target leaves no temp residue"
  else
    bad "local-fallback: directory config target leaves no temp residue"
  fi
  if [ ! -e "$project6/.drafting" ]; then
    pass "local-fallback: directory config target creates no fallback"
  else
    bad "local-fallback: directory config target creates no fallback"
  fi

  # F1: a symlink at the config target is refused rather than replaced.
  local project7="$ROOT/project7"
  if ! make_git_project "$project7" 1; then
    bad "local-fallback: symlink config fixture is created"
    return 0
  fi
  local symlink_target="$project7/.devcontainer/configs/outside-config.json"
  mkdir -p "$(dirname -- "$symlink_target")"
  printf 'sentinel-config\n' >"$symlink_target"
  chmod 600 "$symlink_target"
  ln -s "$symlink_target" "$project7/.devcontainer/drafting.json"
  run_capture "$ROOT/symlink-target.out" "$ROOT/symlink-target.err" \
    "$project7/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-fallback: symlink config target exits 2"
  else
    bad "local-fallback: symlink config target exits 2 (got $RUN_STATUS)"
  fi
  if [ -L "$project7/.devcontainer/drafting.json" ]; then
    pass "local-fallback: symlink config target is left in place"
  else
    bad "local-fallback: symlink config target is left in place"
  fi
  if [ "$(cat "$symlink_target" 2>/dev/null)" = "sentinel-config" ]; then
    pass "local-fallback: symlink config target is not overwritten"
  else
    bad "local-fallback: symlink config target is not overwritten"
  fi
  if [ ! -e "$project7/.drafting" ]; then
    pass "local-fallback: symlink config target creates no fallback"
  else
    bad "local-fallback: symlink config target creates no fallback"
  fi

  # F2/F3: under a caller umask 022 the fallback interior stays private and the
  # lock file is mode 600.
  local project8="$ROOT/project8"
  if ! make_git_project "$project8" 1; then
    bad "local-fallback: umask fixture is created"
    return 0
  fi
  run_capture "$ROOT/umask.out" "$ROOT/umask.err" \
    bash -c 'umask 022; exec "$@"' _ \
    "$project8/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 0 ]; then
    pass "local-fallback: use-local succeeds under umask 022"
  else
    bad "local-fallback: use-local succeeds under umask 022 (got $RUN_STATUS)"
  fi
  assert_mode "local-fallback: umask 022 fallback is mode 700" \
    "$project8/.drafting" 700
  if [ -z "$(find "$project8/.drafting" -mindepth 1 -perm /077 \
    -print -quit)" ]; then
    pass "local-fallback: umask 022 fallback interior has no group/other bits"
  else
    bad "local-fallback: umask 022 fallback interior has no group/other bits"
  fi
  assert_mode "local-fallback: umask 022 config is mode 600" \
    "$project8/.devcontainer/drafting.json" 600
  assert_mode "local-fallback: umask 022 lock is mode 600" \
    "$project8/.devcontainer/.drafting.lock" 600

  # F3: a symlink lock path is refused before it is opened and truncated.
  local project9="$ROOT/project9"
  if ! make_git_project "$project9" 1; then
    bad "local-fallback: symlink lock fixture is created"
    return 0
  fi
  local lock_target="$ROOT/outside-lock"
  printf 'sentinel-lock\n' >"$lock_target"
  chmod 600 "$lock_target"
  ln -s "$lock_target" "$project9/.devcontainer/.drafting.lock"
  run_capture "$ROOT/symlink-lock.out" "$ROOT/symlink-lock.err" \
    "$project9/.devcontainer/bin/drafting" use-local
  if [ "$RUN_STATUS" -eq 2 ]; then
    pass "local-fallback: symlink lock path exits 2"
  else
    bad "local-fallback: symlink lock path exits 2 (got $RUN_STATUS)"
  fi
  if [ -L "$project9/.devcontainer/.drafting.lock" ]; then
    pass "local-fallback: symlink lock path is left in place"
  else
    bad "local-fallback: symlink lock path is left in place"
  fi
  if [ "$(cat "$lock_target" 2>/dev/null)" = "sentinel-lock" ]; then
    pass "local-fallback: symlink lock target is not truncated"
  else
    bad "local-fallback: symlink lock target is not truncated"
  fi
  if [ ! -e "$project9/.drafting" ]; then
    pass "local-fallback: symlink lock path creates no fallback"
  else
    bad "local-fallback: symlink lock path creates no fallback"
  fi
}

case_path_readonly() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "path-readonly: .devcontainer/bin/drafting exists"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local fallback="$PROJECT/.drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  mkdir -p "$fallback"
  chmod 700 "$fallback"
  local expected
  expected="$(realpath -m -- "$fallback")"

  # The implicit fallback prints exactly one absolute path on stdout and the
  # local-only warning on stderr only.
  run_capture "$ROOT/default.out" "$ROOT/default.err" "$helper" path
  assert_exit "path-readonly: default fallback" 0
  if [ "$RUN_STDOUT" = "$expected" ]; then
    pass "path-readonly: default prints exactly the absolute fallback path"
  else
    bad "path-readonly: default prints exactly the absolute fallback path (got '$RUN_STDOUT')"
  fi
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "path-readonly: fallback warning mentions $word"
    else
      bad "path-readonly: fallback warning mentions $word"
    fi
    if printf '%s\n' "$RUN_STDOUT" | grep -qi -- "$word"; then
      bad "path-readonly: fallback warning keeps $word off stdout"
    else
      pass "path-readonly: fallback warning keeps $word off stdout"
    fi
  done

  # Each subpath flag prints the layout path under the root and warns that the
  # missing subpath does not exist, still exiting 0.
  local flag rel want
  for flag in docs specs changes issues ledger; do
    rel="$(default_layout_rel "$flag")"
    want="$(realpath -m -- "$fallback/$rel")"
    run_capture "$ROOT/$flag.out" "$ROOT/$flag.err" "$helper" path "--$flag"
    assert_exit "path-readonly: --$flag" 0
    if [ "$RUN_STDOUT" = "$want" ]; then
      pass "path-readonly: --$flag prints $rel under the root"
    else
      bad "path-readonly: --$flag prints $rel under the root (got '$RUN_STDOUT', want '$want')"
    fi
    if printf '%s\n' "$RUN_STDERR" | grep -qF -- "does not exist" &&
      printf '%s\n' "$RUN_STDERR" | grep -qF -- "$want"; then
      pass "path-readonly: --$flag warns about the missing subpath on stderr"
    else
      bad "path-readonly: --$flag warns about the missing subpath on stderr"
    fi
  done

  # Multiple flags, an unknown flag, and a positional argument are usage errors.
  run_capture "$ROOT/multi.out" "$ROOT/multi.err" "$helper" path --docs --specs
  assert_exit "path-readonly: multiple flags" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "path-readonly: multiple flags write nothing to stdout"
  else
    bad "path-readonly: multiple flags write nothing to stdout"
  fi
  run_capture "$ROOT/multi2.out" "$ROOT/multi2.err" "$helper" path --store --ledger
  assert_exit "path-readonly: --store with a layout flag" 2
  run_capture "$ROOT/unknown.out" "$ROOT/unknown.err" "$helper" path --bogus
  assert_exit "path-readonly: unknown flag" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "path-readonly: unknown flag writes nothing to stdout"
  else
    bad "path-readonly: unknown flag writes nothing to stdout"
  fi

  # Nothing was cloned, created, or written while the root existed.
  if [ ! -e "$cfg" ]; then
    pass "path-readonly: path writes no config"
  else
    bad "path-readonly: path writes no config"
  fi
  if [ ! -e "$XDG_DATA_HOME/openspec/stores/registry.yaml" ]; then
    pass "path-readonly: path creates no store registry"
  else
    bad "path-readonly: path creates no store registry"
  fi
  if [ -z "$(find "$fallback" -mindepth 1 -print -quit)" ]; then
    pass "path-readonly: path materializes nothing in the fallback"
  else
    bad "path-readonly: path materializes nothing in the fallback"
  fi

  # A missing root exits 4 for the root and every subpath, and creates nothing.
  rm -rf "$fallback"
  run_capture "$ROOT/absent.out" "$ROOT/absent.err" "$helper" path
  assert_exit "path-readonly: missing root" 4
  if [ -z "$RUN_STDOUT" ]; then
    pass "path-readonly: missing root writes nothing to stdout"
  else
    bad "path-readonly: missing root writes nothing to stdout"
  fi
  if [ ! -e "$fallback" ]; then
    pass "path-readonly: missing root is not created"
  else
    bad "path-readonly: missing root is not created"
  fi
  run_capture "$ROOT/absent-docs.out" "$ROOT/absent-docs.err" \
    "$helper" path --docs
  assert_exit "path-readonly: missing root with --docs" 4
  if [ -z "$RUN_STDOUT" ]; then
    pass "path-readonly: missing root with --docs writes nothing to stdout"
  else
    bad "path-readonly: missing root with --docs writes nothing to stdout"
  fi
}

case_store_path() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "store-path: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "store-path: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local store_root="$ROOT/store-root"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup store-id --path "$store_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "store-path: store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  local registry="$XDG_DATA_HOME/openspec/stores/registry.yaml"

  # A custom openspec_root moves specs and changes under it.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$store_root",
  "store": "store-id",
  "openspec_root": "control"
}
JSON
  run_capture "$ROOT/store.out" "$ROOT/store.err" "$helper" path --store
  assert_exit "store-path: --store" 0
  if [ "$RUN_STDOUT" = "store-id" ]; then
    pass "store-path: --store prints only the store ID"
  else
    bad "store-path: --store prints only the store ID (got '$RUN_STDOUT')"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'local-only' &&
    printf '%s\n' "$RUN_STDERR" | grep -qi 'privacy is not verified'; then
    pass "store-path: --store warns local-only and privacy is not verified"
  else
    bad "store-path: --store warns local-only and privacy is not verified"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'unbacked\|unsynced'; then
    bad "store-path: --store keeps the fallback unbacked/unsynced text off a local config"
  else
    pass "store-path: --store keeps the fallback unbacked/unsynced text off a local config"
  fi
  run_capture "$ROOT/specs.out" "$ROOT/specs.err" "$helper" path --specs
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root/control/specs")" ]; then
    pass "store-path: --specs follows a custom openspec_root"
  else
    bad "store-path: --specs follows a custom openspec_root (got '$RUN_STDOUT')"
  fi
  run_capture "$ROOT/changes.out" "$ROOT/changes.err" "$helper" path --changes
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root/control/changes")" ]; then
    pass "store-path: --changes follows a custom openspec_root"
  else
    bad "store-path: --changes follows a custom openspec_root (got '$RUN_STDOUT')"
  fi

  # A non-fallback local config warns that privacy is not verified, with the
  # local-only text rather than the fallback's unbacked/unsynced text.
  run_capture "$ROOT/local-docs.out" "$ROOT/local-docs.err" \
    "$helper" path --docs
  assert_exit "store-path: local --docs" 0
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root/docs")" ]; then
    pass "store-path: local --docs prints the docs path under the root"
  else
    bad "store-path: local --docs prints the docs path under the root (got '$RUN_STDOUT')"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'local-only' &&
    printf '%s\n' "$RUN_STDERR" | grep -qi 'privacy is not verified'; then
    pass "store-path: local --docs warns local-only and privacy is not verified"
  else
    bad "store-path: local --docs warns local-only and privacy is not verified"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'unbacked\|unsynced'; then
    bad "store-path: local --docs keeps the fallback unbacked/unsynced text off a local config"
  else
    pass "store-path: local --docs keeps the fallback unbacked/unsynced text off a local config"
  fi

  # Without an override, specs and changes default under openspec/.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$store_root",
  "store": "store-id"
}
JSON
  run_capture "$ROOT/default-specs.out" "$ROOT/default-specs.err" \
    "$helper" path --specs
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root/openspec/specs")" ]; then
    pass "store-path: --specs defaults under openspec/"
  else
    bad "store-path: --specs defaults under openspec/ (got '$RUN_STDOUT')"
  fi
  run_capture "$ROOT/default-changes.out" "$ROOT/default-changes.err" \
    "$helper" path --changes
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$store_root/openspec/changes")" ]; then
    pass "store-path: --changes defaults under openspec/"
  else
    bad "store-path: --changes defaults under openspec/ (got '$RUN_STDOUT')"
  fi

  # --store still prints the configured ID when the store is unregistered, and
  # the read itself does not rewrite the registry.
  run_capture "$ROOT/unreg.out" "$ROOT/unreg.err" \
    "$real_openspec" store unregister store-id --json
  local registry_after=""
  if [ -f "$registry" ]; then
    registry_after="$(sha256sum "$registry" | awk '{print $1}')"
  fi
  run_capture "$ROOT/unreg-path.out" "$ROOT/unreg-path.err" \
    "$helper" path --store
  assert_exit "store-path: --store while unregistered" 0
  if [ "$RUN_STDOUT" = "store-id" ]; then
    pass "store-path: --store prints the ID even when unregistered"
  else
    bad "store-path: --store prints the ID even when unregistered (got '$RUN_STDOUT')"
  fi
  if [ -n "$registry_after" ] && [ -f "$registry" ] &&
    [ "$registry_after" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "store-path: path leaves the store registry unchanged"
  elif [ -z "$registry_after" ] && [ ! -f "$registry" ]; then
    pass "store-path: path creates no store registry of its own"
  else
    bad "store-path: path leaves the store registry unchanged"
  fi

  # A fallback source (a local config pointing at .drafting) also warns from
  # --store, with the unbacked/unsynced wording.
  mkdir -p "$PROJECT/.drafting"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$PROJECT/.drafting",
  "store": "fallback-store-id"
}
JSON
  run_capture "$ROOT/fallback-store.out" "$ROOT/fallback-store.err" \
    "$helper" path --store
  assert_exit "store-path: fallback --store" 0
  if [ "$RUN_STDOUT" = "fallback-store-id" ]; then
    pass "store-path: fallback --store prints the store ID"
  else
    bad "store-path: fallback --store prints the store ID (got '$RUN_STDOUT')"
  fi
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "store-path: fallback --store warning mentions $word"
    else
      bad "store-path: fallback --store warning mentions $word"
    fi
  done
  if printf '%s\n' "$RUN_STDOUT" | grep -qi 'unbacked\|unsynced\|local-only'; then
    bad "store-path: fallback --store keeps the warning off stdout"
  else
    pass "store-path: fallback --store keeps the warning off stdout"
  fi

  # A missing store ID is exit 2, not a path.
  rm -f "$cfg"
  mkdir -p "$PROJECT/.drafting"
  run_capture "$ROOT/no-id.out" "$ROOT/no-id.err" "$helper" path --store
  assert_exit "store-path: missing store ID" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "store-path: missing store ID writes nothing to stdout"
  else
    bad "store-path: missing store ID writes nothing to stdout"
  fi
}

case_status() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "status: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "status: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local fallback="$PROJECT/.drafting"
  local remote_root="$ROOT/remote-root"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup status-id --path "$remote_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "status: remote store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  mkdir -p "$fallback"
  chmod 700 "$fallback"
  printf 'keep\n' >"$fallback/keep.txt"

  status_has() {
    if printf '%s\n' "$RUN_STDOUT" | grep -qF -- "$1"; then
      pass "status: $2"
    else
      bad "status: $2"
    fi
  }

  # A remote private config with an existing .drafting keeps it and reports the
  # fallback inactive.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/status-repo",
  "path": "$remote_root",
  "store": "status-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/remote.out" "$ROOT/remote.err" "$helper" status
  assert_exit "status: remote private config" 0
  status_has "source: config" "human output names the source"
  status_has "mode: remote" "human output names the mode"
  status_has "root: $(realpath -m -- "$remote_root")" "human output names the root"
  status_has "label: private" "human output names the label"
  status_has "visibility: private" "human output names the visibility"
  status_has "store: status-id" "human output names the store"
  status_has "registration: registered" "human output names the registration"
  status_has "doctor: healthy" "human output names the doctor state"
  status_has "fallback.present: true" "human output reports the fallback present"
  status_has "fallback.active: false" "human output reports the fallback inactive"
  if [ "$(cat "$fallback/keep.txt" 2>/dev/null)" = "keep" ]; then
    pass "status: remote config leaves existing .drafting data intact"
  else
    bad "status: remote config leaves existing .drafting data intact"
  fi
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "status: status leaves the config unchanged"
  else
    bad "status: status leaves the config unchanged"
  fi
  if [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "status: status takes no writer lock"
  else
    bad "status: status takes no writer lock"
  fi

  # A local config reports local-only and the unbacked/unsynced warnings.
  local local_root="$ROOT/local-root"
  run_capture "$ROOT/local-setup.out" "$ROOT/local-setup.err" \
    "$real_openspec" store setup local-id --path "$local_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "status: local store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$local_root",
  "store": "local-id"
}
JSON
  run_capture "$ROOT/local.out" "$ROOT/local.err" "$helper" status
  assert_exit "status: local config" 0
  status_has "mode: local" "local config reports the local mode"
  status_has "label: local-only" "local config reports the local-only label"
  status_has "visibility: local-only" "local config reports local-only visibility"
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "status: local config warning mentions $word"
    else
      bad "status: local config warning mentions $word"
    fi
  done

  # With no config the fallback is active and remains read-only.
  rm -f "$cfg"
  run_capture "$ROOT/fallback.out" "$ROOT/fallback.err" "$helper" status
  assert_exit "status: fallback config" 0
  status_has "source: fallback" "fallback reports the fallback source"
  status_has "mode: fallback" "fallback reports the fallback mode"
  status_has "label: local-only" "fallback reports the local-only label"
  status_has "fallback.present: true" "fallback reports itself present"
  status_has "fallback.active: true" "fallback reports itself active"
  if [ "$(cat "$fallback/keep.txt" 2>/dev/null)" = "keep" ]; then
    pass "status: fallback keeps existing data intact"
  else
    bad "status: fallback keeps existing data intact"
  fi
  if [ ! -e "$cfg" ]; then
    pass "status: fallback status writes no config"
  else
    bad "status: fallback status writes no config"
  fi

  # A configured remote that is not cloned reports the missing root and exits 4.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/absent-repo",
  "path": "$ROOT/absent-root",
  "store": "status-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/absent.out" "$ROOT/absent.err" "$helper" status
  assert_exit "status: missing remote root" 4
  status_has "root: $(realpath -m -- "$ROOT/absent-root")" \
    "missing remote root still reports the root"
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'unavailable\|missing\|warning'; then
    pass "status: missing remote root warns on stderr"
  else
    bad "status: missing remote root warns on stderr"
  fi
}

case_store_status() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "store-status: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "store-status: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local store_root="$ROOT/json-store"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup json-id --path "$store_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "store-status: store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$store_root",
  "store": "json-id"
}
JSON
  local registry="$XDG_DATA_HOME/openspec/stores/registry.yaml"
  local registry_before=""
  if [ -f "$registry" ]; then
    registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  fi

  # Registered and healthy: one parseable object with every key.
  run_capture "$ROOT/healthy.out" "$ROOT/healthy.err" "$helper" status --json
  assert_exit "store-status: registered healthy" 0
  assert_status_schema "store-status: registered healthy" "$ROOT/healthy.out"
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    source config
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    mode local
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    root "$(realpath -m -- "$store_root")"
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    label local-only
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    visibility local-only
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    store json-id
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    registration registered
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    doctor healthy
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    fallback.present false
  assert_json_field "store-status: registered healthy" "$ROOT/healthy.out" \
    fallback.active false
  if [ -n "$registry_before" ] && [ -f "$registry" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "store-status: status leaves the store registry unchanged"
  else
    bad "store-status: status leaves the store registry unchanged"
  fi

  # A registered store whose OpenSpec root is broken is unhealthy, not unknown.
  rm -f "$store_root/openspec/config.yaml"
  run_capture "$ROOT/unhealthy.out" "$ROOT/unhealthy.err" \
    "$helper" status --json
  assert_exit "store-status: unhealthy" 0
  assert_status_schema "store-status: unhealthy" "$ROOT/unhealthy.out"
  assert_json_field "store-status: unhealthy" "$ROOT/unhealthy.out" \
    registration registered
  assert_json_field "store-status: unhealthy" "$ROOT/unhealthy.out" \
    doctor unhealthy

  # An unregistered ID is distinguished from the other states.
  run_capture "$ROOT/unreg.out" "$ROOT/unreg.err" \
    "$real_openspec" store unregister json-id --json
  run_capture "$ROOT/unregistered.out" "$ROOT/unregistered.err" \
    "$helper" status --json
  assert_exit "store-status: unregistered" 0
  assert_status_schema "store-status: unregistered" "$ROOT/unregistered.out"
  assert_json_field "store-status: unregistered" "$ROOT/unregistered.out" \
    registration unregistered
  assert_json_field "store-status: unregistered" "$ROOT/unregistered.out" \
    doctor unknown

  # A registration whose root was deleted is stale and doctor is unhealthy.
  local stale_root="$ROOT/stale-store"
  run_capture "$ROOT/stale-setup.out" "$ROOT/stale-setup.err" \
    "$real_openspec" store setup stale-id --path "$stale_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "store-status: stale store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  rm -rf "$stale_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-repo",
  "path": "$stale_root",
  "store": "stale-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/stale.out" "$ROOT/stale.err" "$helper" status --json
  assert_exit "store-status: stale root is unavailable" 4
  assert_status_schema "store-status: stale" "$ROOT/stale.out"
  assert_json_field "store-status: stale" "$ROOT/stale.out" \
    root "$(realpath -m -- "$stale_root")"
  assert_json_field "store-status: stale" "$ROOT/stale.out" store stale-id
  assert_json_field "store-status: stale" "$ROOT/stale.out" \
    registration stale
  assert_json_field "store-status: stale" "$ROOT/stale.out" \
    doctor unhealthy

  # Public and unknown visibility print the object and exit 3.
  local pub_root="$ROOT/pub-store"
  run_capture "$ROOT/pub-setup.out" "$ROOT/pub-setup.err" \
    "$real_openspec" store setup pub-id --path "$pub_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "store-status: public store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/pub-repo",
  "path": "$pub_root",
  "store": "pub-id",
  "visibility": "public",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/public-human.out" "$ROOT/public-human.err" "$helper" status
  assert_exit "store-status: public visibility (human)" 3
  if printf '%s\n' "$RUN_STDOUT" | grep -qF 'label: public' &&
    printf '%s\n' "$RUN_STDOUT" | grep -qF 'visibility: public'; then
    pass "store-status: public human block labels the visibility public"
  else
    bad "store-status: public human block labels the visibility public"
  fi
  run_capture "$ROOT/public.out" "$ROOT/public.err" "$helper" status --json
  assert_exit "store-status: public visibility" 3
  assert_status_schema "store-status: public" "$ROOT/public.out"
  assert_json_field "store-status: public" "$ROOT/public.out" \
    visibility public
  assert_json_field "store-status: public" "$ROOT/public.out" label public
  assert_json_field "store-status: public" "$ROOT/public.out" \
    registration registered
  assert_json_field "store-status: public" "$ROOT/public.out" doctor healthy
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'public\|refus'; then
    pass "store-status: public refusal is named in warnings"
  else
    bad "store-status: public refusal is named in warnings"
  fi

  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/pub-repo",
  "path": "$pub_root",
  "store": "pub-id",
  "visibility": "unknown",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/unknown.out" "$ROOT/unknown.err" "$helper" status --json
  assert_exit "store-status: unknown visibility" 3
  assert_status_schema "store-status: unknown visibility" "$ROOT/unknown.out"
  assert_json_field "store-status: unknown visibility" "$ROOT/unknown.out" \
    visibility unknown
  assert_json_field "store-status: unknown visibility" "$ROOT/unknown.out" \
    label unknown

  # status created nothing in the project or the fallback.
  if [ ! -e "$PROJECT/.drafting" ]; then
    pass "store-status: status creates no fallback"
  else
    bad "store-status: status creates no fallback"
  fi
  if [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "store-status: status takes no writer lock"
  else
    bad "store-status: status takes no writer lock"
  fi
}

# Status reports both roots: the JSON gains drafting_root, store_root, and
# store_path while root stays the drafting root, and the human block names the
# store root. A missing nested store warns without moving root, and a legacy
# config keeps every existing field while adding the new ones at the drafting
# root.
case_multi_store_status() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-status: .devcontainer/bin/drafting exists"
    return 0
  fi

  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/status-root"
  local store_root="$config_root/stores/a"
  mkdir -p "$store_root/openspec"
  printf 'version: 1\n' >"$store_root/openspec/config.yaml"
  write_store_metadata "$store_root" "status-store"

  # A nested store: one JSON object that names both roots and the relative
  # store_path, with root still the drafting root.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "status-store",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/nested.out" "$ROOT/nested.err" \
    "$helper" status --json
  assert_exit "multi-store-status: nested store" 0
  assert_status_schema "multi-store-status: nested store" "$ROOT/nested.out"
  assert_json_field "multi-store-status: nested store" "$ROOT/nested.out" \
    store_root "$(realpath -m -- "$store_root")"
  assert_json_field "multi-store-status: nested store" "$ROOT/nested.out" \
    drafting_root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: nested store" "$ROOT/nested.out" \
    root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: nested store" "$ROOT/nested.out" \
    store_path stores/a

  # store_root in the JSON is exactly what path --store-root prints.
  run_capture "$ROOT/path-root.out" "$ROOT/path-root.err" \
    "$helper" path --store-root
  assert_exit "multi-store-status: path --store-root" 0
  assert_json_field "multi-store-status: store_root matches path" \
    "$ROOT/nested.out" store_root "$RUN_STDOUT"

  # The human block names the same store root.
  run_capture "$ROOT/nested-human.out" "$ROOT/nested-human.err" \
    "$helper" status
  assert_exit "multi-store-status: nested human" 0
  if printf '%s\n' "$RUN_STDOUT" |
    grep -qxF "store-root: $(realpath -m -- "$store_root")"; then
    pass "multi-store-status: human block names the store root"
  else
    bad "multi-store-status: human block names the store root"
  fi

  # A missing nested store warns, keeps root at the drafting root, and exits 0.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "status-store",
  "store_path": "stores/missing"
}
JSON
  run_capture "$ROOT/missing-store.out" "$ROOT/missing-store.err" \
    "$helper" status --json
  assert_exit "multi-store-status: missing nested store" 0
  assert_json_field "multi-store-status: missing nested store" \
    "$ROOT/missing-store.out" root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: missing nested store" \
    "$ROOT/missing-store.out" drafting_root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: missing nested store" \
    "$ROOT/missing-store.out" store_root \
    "$(realpath -m -- "$config_root/stores/missing")"
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'store root.*unavailable'; then
    pass "multi-store-status: missing nested store warns"
  else
    bad "multi-store-status: missing nested store warns (got '$RUN_STDERR')"
  fi

  # A legacy config without store_path keeps the old fields and adds the new
  # ones at the drafting root.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "status-store"
}
JSON
  run_capture "$ROOT/legacy.out" "$ROOT/legacy.err" \
    "$helper" status --json
  assert_exit "multi-store-status: legacy config" 0
  assert_status_schema "multi-store-status: legacy config" "$ROOT/legacy.out"
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    source config
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    store status-store
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    drafting_root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    store_root "$(realpath -m -- "$config_root")"
  assert_json_field "multi-store-status: legacy config" "$ROOT/legacy.out" \
    store_path .
}

# check reports the store root itself: OK for a healthy nested store, FAIL for a
# missing or mismatched one, and exit 2 for an invalid store_path. Layout is
# checked under the store root, and the report never echoes an absolute path.
case_multi_store_check() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "multi-store-check: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "multi-store-check: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local config_root="$ROOT/check-root"
  local store_root="$config_root/stores/a"

  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup check-nested --path "$store_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "multi-store-check: nested store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  mkdir -p "$store_root/docs" "$store_root/issues" "$store_root/ledger"

  check_has() {
    if printf '%s\n' "$RUN_STDOUT" | grep -qF -- "$1"; then
      pass "multi-store-check: $2"
    else
      bad "multi-store-check: $2"
    fi
  }
  check_lacks() {
    if printf '%s\n' "$RUN_STDOUT" | grep -qE -- "$1"; then
      bad "multi-store-check: $2"
    else
      pass "multi-store-check: $2"
    fi
  }
  assert_no_absolute_path() {
    if printf '%s\n' "$RUN_STDOUT" |
      grep -qE '(^|[[:space:]])/[^[:space:]]+'; then
      bad "multi-store-check: $1 names no absolute path"
    else
      pass "multi-store-check: $1 names no absolute path"
    fi
  }

  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "check-nested",
  "store_path": "stores/a"
}
JSON

  # A registered, healthy nested store is OK and exits 0 with no warnings.
  run_capture "$ROOT/healthy.out" "$ROOT/healthy.err" "$helper" check
  assert_exit "multi-store-check: healthy nested store" 0
  check_has "OK store-root" "healthy nested store"
  check_lacks '^(WARN|FAIL) ' "healthy nested store has no warnings or failures"
  assert_no_absolute_path "healthy nested store"
  if [ -z "$RUN_STDERR" ]; then
    pass "multi-store-check: healthy nested store writes nothing to stderr"
  else
    bad "multi-store-check: healthy nested store writes nothing to stderr (got '$RUN_STDERR')"
  fi

  # Layout checks resolve under the store root: removing the nested docs while a
  # drafting-root docs exists still warns, so the drafting-root copy is not used.
  mkdir -p "$config_root/docs"
  rm -rf "$store_root/docs"
  run_capture "$ROOT/layout.out" "$ROOT/layout.err" "$helper" check
  assert_exit "multi-store-check: missing store-root layout" 0
  check_has "WARN layout-docs" "layout is checked under the store root"
  rm -rf "$config_root/docs"
  mkdir -p "$store_root/docs"

  # A missing nested store fails the store-root check and exits 1.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "check-nested",
  "store_path": "stores/missing"
}
JSON
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" "$helper" check
  assert_exit "multi-store-check: missing nested store" 1
  check_has "FAIL store-root" "missing nested store"
  assert_no_absolute_path "missing nested store"

  # A config ID that disagrees with the store-root metadata fails the
  # store-root check and exits 1.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "other-nested",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/mismatch.out" "$ROOT/mismatch.err" "$helper" check
  assert_exit "multi-store-check: config ID mismatch" 1
  check_has "FAIL store-root" "config ID mismatch"
  assert_no_absolute_path "config ID mismatch"

  # An invalid store_path is a config error: exit 2 with a store-root or
  # config-error line and no absolute path.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "check-nested",
  "store_path": "../escape"
}
JSON
  run_capture "$ROOT/invalid.out" "$ROOT/invalid.err" "$helper" check
  assert_exit "multi-store-check: invalid store_path" 2
  if printf '%s\n' "$RUN_STDOUT" | grep -qE '^FAIL (store-root|store)(: |$)'; then
    pass "multi-store-check: invalid store_path names the failure"
  else
    bad "multi-store-check: invalid store_path names the failure"
  fi
  assert_no_absolute_path "invalid store_path"

  # Invalid store-root metadata is a store-root failure: exit 2 with a path-free
  # FAIL store-root line and no absolute path in the report.
  printf 'version: 1\nid: bad id\n' \
    >"$store_root/.openspec-store/store.yaml"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$config_root",
  "store": "check-nested",
  "store_path": "stores/a"
}
JSON
  run_capture "$ROOT/bad-metadata.out" "$ROOT/bad-metadata.err" "$helper" check
  assert_exit "multi-store-check: invalid metadata" 2
  check_has "FAIL store-root" "invalid metadata fails the store-root check"
  check_lacks '^FAIL store:' "invalid metadata emits no generic store line"
  assert_no_absolute_path "invalid metadata"
}

# Check reports health without writing. It resolves through the same precedence
# path as path and status, tags every line, and exits 4 for a missing root, 3 for
# a privacy refusal, 2 for a missing store ID, and 1 for an operational failure.
case_check() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "check: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "check: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local store_root="$ROOT/check-store"
  run_capture "$ROOT/setup.out" "$ROOT/setup.err" \
    "$real_openspec" store setup check-id --path "$store_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "check: store fixture is created (got $RUN_STATUS)"
    return 0
  fi
  mkdir -p "$store_root/docs" "$store_root/issues" "$store_root/ledger"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$store_root",
  "store": "check-id"
}
JSON
  local registry="$XDG_DATA_HOME/openspec/stores/registry.yaml"
  local registry_before=""
  if [ -f "$registry" ]; then
    registry_before="$(sha256sum "$registry" | awk '{print $1}')"
  fi
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  touch "$ROOT/marker"

  check_has() {
    if printf '%s\n' "$RUN_STDOUT" | grep -qF -- "$1"; then
      pass "check: $2"
    else
      bad "check: $2"
    fi
  }

  # A registered, healthy store with every layout root is all OK and exit 0.
  run_capture "$ROOT/healthy.out" "$ROOT/healthy.err" "$helper" check
  assert_exit "check: healthy registered store" 0
  if [ -n "$RUN_STDOUT" ]; then
    if printf '%s\n' "$RUN_STDOUT" | grep -qvE '^(OK|WARN|FAIL) '; then
      bad "check: every line is tagged OK, WARN, or FAIL"
    else
      pass "check: every line is tagged OK, WARN, or FAIL"
    fi
  else
    bad "check: every line is tagged OK, WARN, or FAIL (no output)"
  fi
  if printf '%s\n' "$RUN_STDOUT" | grep -qE '^(WARN|FAIL) '; then
    bad "check: healthy store has no warnings or failures"
  else
    pass "check: healthy store has no warnings or failures"
  fi
  local needle
  for needle in \
    "OK root" \
    "OK store" \
    "OK store-registration" \
    "OK store-doctor" \
    "OK fallback-ignore" \
    "OK layout-docs" \
    "OK layout-specs" \
    "OK layout-changes" \
    "OK layout-issues" \
    "OK layout-ledger" \
    "OK fallback-local" \
    "OK privacy" \
    "OK verified-stale"; do
    check_has "$needle" "$needle"
  done
  if [ -z "$RUN_STDERR" ]; then
    pass "check: healthy check writes nothing to stderr"
  else
    bad "check: healthy check writes nothing to stderr (got '$RUN_STDERR')"
  fi
  if [ -z "$(find "$PROJECT" -path "$PROJECT/.git" -prune -o \
    -newer "$ROOT/marker" -print -quit)" ]; then
    pass "check: healthy check creates or mutates nothing in the project"
  else
    bad "check: healthy check creates or mutates nothing in the project"
  fi
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "check: check leaves the config unchanged"
  else
    bad "check: check leaves the config unchanged"
  fi
  if [ -n "$registry_before" ] && [ -f "$registry" ] &&
    [ "$registry_before" = "$(sha256sum "$registry" | awk '{print $1}')" ]; then
    pass "check: check leaves the store registry unchanged"
  else
    bad "check: check leaves the store registry unchanged"
  fi
  if [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "check: check takes no writer lock"
  else
    bad "check: check takes no writer lock"
  fi
  if [ ! -e "$PROJECT/.drafting" ]; then
    pass "check: check does not create the fallback"
  else
    bad "check: check does not create the fallback"
  fi

  # --verify is accepted now, behaves like check, and writes nothing.
  run_capture "$ROOT/verify.out" "$ROOT/verify.err" "$helper" check --verify
  assert_exit "check: --verify is accepted" 0
  if [ "$(cat "$ROOT/verify.out")" = "$(cat "$ROOT/healthy.out")" ]; then
    pass "check: --verify behaves like check"
  else
    bad "check: --verify behaves like check"
  fi
  if [ -z "$(find "$PROJECT" -path "$PROJECT/.git" -prune -o \
    -newer "$ROOT/marker" -print -quit)" ]; then
    pass "check: --verify creates or mutates nothing"
  else
    bad "check: --verify creates or mutates nothing"
  fi

  # check takes only --strict and --verify; an unknown flag is a usage error.
  run_capture "$ROOT/unknown.out" "$ROOT/unknown.err" "$helper" check --bogus
  assert_exit "check: unknown flag" 2
  if [ -z "$RUN_STDOUT" ]; then
    pass "check: unknown flag writes no report"
  else
    bad "check: unknown flag writes no report"
  fi

  # Missing optional layout roots warn and exit 0; --strict turns the warning
  # into exit 1.
  rm -rf "$store_root/docs" "$store_root/issues" "$store_root/ledger"
  run_capture "$ROOT/layout.out" "$ROOT/layout.err" "$helper" check
  assert_exit "check: missing optional layout roots" 0
  for needle in "WARN layout-docs" "WARN layout-issues" "WARN layout-ledger"; do
    check_has "$needle" "$needle"
  done
  check_has "OK layout-specs" "missing layout keeps specs OK"
  run_capture "$ROOT/layout-strict.out" "$ROOT/layout-strict.err" \
    "$helper" check --strict
  assert_exit "check: --strict with warnings" 1
  check_has "WARN layout-docs" "--strict still reports the warning"

  # A remote default root embeds the repository slug. check must not echo that
  # private name on stdout or stderr.
  local sentinel_root="$ROOT/repos/acme/sentinel-repo"
  mkdir -p "$(dirname -- "$sentinel_root")"
  run_capture "$ROOT/sentinel-setup.out" "$ROOT/sentinel-setup.err" \
    "$real_openspec" store setup sentinel-id --path "$sentinel_root" \
    --no-init-git --json
  if [ "$RUN_STATUS" -ne 0 ]; then
    bad "check: sentinel store fixture is created"
  else
    export REPO_ROOT="$ROOT/repos"
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/sentinel-repo",
  "store": "sentinel-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
    run_capture "$ROOT/sentinel.out" "$ROOT/sentinel.err" "$helper" check
    assert_exit "check: remote default root" 0
    check_has "OK root" "remote default root"
    if printf '%s\n%s\n' "$RUN_STDOUT" "$RUN_STDERR" |
      grep -qF -- "sentinel-repo"; then
      bad "check: does not echo the private repository slug"
    else
      pass "check: does not echo the private repository slug"
    fi
  fi

  # An inactive fallback is not gated by the ignore rule. A healthy remote
  # config in a project with no .drafting ignore rule and no .drafting
  # directory is OK; an existing .drafting directory still requires the rule.
  local inactive="$ROOT/inactive-fallback"
  if make_git_project "$inactive" 0; then
    local inactive_helper="$inactive/.devcontainer/bin/drafting"
    local inactive_store="$ROOT/inactive-store"
    run_capture "$ROOT/inactive-setup.out" "$ROOT/inactive-setup.err" \
      "$real_openspec" store setup inactive-id --path "$inactive_store" \
      --no-init-git --json
    if [ "$RUN_STATUS" -ne 0 ]; then
      bad "check: inactive fallback store fixture is created"
    else
      write_config "$inactive/.devcontainer/drafting.json" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/inactive-repo",
  "path": "$inactive_store",
  "store": "inactive-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
      run_capture "$ROOT/inactive.out" "$ROOT/inactive.err" \
        "$inactive_helper" check
      assert_exit "check: inactive fallback without ignore rule" 0
      check_has "OK fallback-ignore" \
        "inactive fallback reports the ignore check as not applicable"
      if printf '%s\n' "$RUN_STDOUT" |
        grep -qE '^(WARN|FAIL) fallback-ignore'; then
        bad "check: inactive fallback does not fail the ignore check"
      else
        pass "check: inactive fallback does not fail the ignore check"
      fi

      mkdir -p "$inactive/.drafting"
      run_capture "$ROOT/inactive-dir.out" "$ROOT/inactive-dir.err" \
        "$inactive_helper" check
      assert_exit "check: inactive fallback directory unignored" 1
      check_has "FAIL fallback-ignore" \
        "an existing unignored .drafting is still a failure"
    fi
  else
    bad "check: inactive fallback project fixture is created"
  fi

  # A missing root fails with exit 4 and is not created.
  rm -f "$cfg"
  rm -rf "$PROJECT/.drafting"
  run_capture "$ROOT/root.out" "$ROOT/root.err" "$helper" check
  assert_exit "check: missing root" 4
  check_has "FAIL root" "missing root"
  if [ ! -e "$PROJECT/.drafting" ]; then
    pass "check: missing root is not created"
  else
    bad "check: missing root is not created"
  fi
  run_capture "$ROOT/root-strict.out" "$ROOT/root-strict.err" \
    "$helper" check --strict
  assert_exit "check: missing root with --strict" 4

  # An unignored fallback fails with exit 1 before any write, and the active
  # fallback warning keeps the local-only/unbacked/unsynced labels.
  local bare="$ROOT/unignored"
  if make_git_project "$bare" 0; then
    local bare_helper="$bare/.devcontainer/bin/drafting"
    run_capture "$ROOT/bare-setup.out" "$ROOT/bare-setup.err" \
      "$real_openspec" store setup unignore-id --path "$bare/.drafting" \
      --no-init-git --json
    if [ "$RUN_STATUS" -ne 0 ]; then
      bad "check: unignored fallback store fixture is created"
    else
      run_capture "$ROOT/unignored.out" "$ROOT/unignored.err" \
        "$bare_helper" check
      assert_exit "check: unignored fallback" 1
      check_has "FAIL fallback-ignore" "unignored fallback"
      check_has "WARN fallback-local" "active fallback warns"
      local word
      for word in local-only unbacked unsynced; do
        if printf '%s\n' "$RUN_STDOUT" | grep -qi -- "$word"; then
          pass "check: fallback warning mentions $word"
        else
          bad "check: fallback warning mentions $word"
        fi
      done
      if [ ! -e "$bare/.devcontainer/drafting.json" ] &&
        [ ! -e "$bare/.devcontainer/.drafting.lock" ]; then
        pass "check: unignored fallback check writes no config or lock"
      else
        bad "check: unignored fallback check writes no config or lock"
      fi
    fi
  else
    bad "check: unignored fallback project fixture is created"
  fi
}

# Store failures are operational failures (exit 1) except a missing/invalid store
# ID (exit 2) and a public/unknown visibility privacy refusal (exit 3). Check
# reads the registry and doctor JSON and never repairs anything.
case_store_check() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "store-check: .devcontainer/bin/drafting exists"
    return 0
  fi
  local real_openspec
  real_openspec="$(command -v openspec)"
  if [ -z "$real_openspec" ]; then
    bad "store-check: openspec is installed"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"

  check_has() {
    if printf '%s\n' "$RUN_STDOUT" | grep -qF -- "$1"; then
      pass "store-check: $2"
    else
      bad "store-check: $2"
    fi
  }
  setup_store() {
    local id="$1" root="$2"
    run_capture "$ROOT/setup-$id.out" "$ROOT/setup-$id.err" \
      "$real_openspec" store setup "$id" --path "$root" --no-init-git --json
    if [ "$RUN_STATUS" -ne 0 ]; then
      bad "store-check: store fixture $id is created (got $RUN_STATUS)"
      return 1
    fi
    mkdir -p "$root/docs" "$root/issues" "$root/ledger"
    return 0
  }

  # An unregistered store is a registration failure, not a missing root.
  if setup_store unreg-id "$ROOT/unreg-root"; then
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$ROOT/unreg-root",
  "store": "unreg-id"
}
JSON
    run_capture "$ROOT/unreg.out" "$ROOT/unreg.err" \
      "$real_openspec" store unregister unreg-id --json
    run_capture "$ROOT/unreg-check.out" "$ROOT/unreg-check.err" "$helper" check
    assert_exit "store-check: unregistered store" 1
    check_has "OK root" "unregistered store keeps an available root"
    check_has "FAIL store-registration" "unregistered store"
  fi

  # A store whose OpenSpec root lost its config is unhealthy.
  if setup_store unhealthy-id "$ROOT/unhealthy-root"; then
    rm -f "$ROOT/unhealthy-root/openspec/config.yaml"
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$ROOT/unhealthy-root",
  "store": "unhealthy-id"
}
JSON
    run_capture "$ROOT/unhealthy-check.out" "$ROOT/unhealthy-check.err" \
      "$helper" check
    assert_exit "store-check: unhealthy store" 1
    check_has "OK store-registration" "unhealthy store is still registered"
    check_has "FAIL store-doctor" "unhealthy store"
  fi

  # Metadata with a version other than 1 is unhealthy too.
  if setup_store version-id "$ROOT/version-root"; then
    printf 'version: 2\nid: version-id\n' \
      >"$ROOT/version-root/.openspec-store/store.yaml"
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$ROOT/version-root",
  "store": "version-id"
}
JSON
    run_capture "$ROOT/version-check.out" "$ROOT/version-check.err" \
      "$helper" check
    assert_exit "store-check: metadata version mismatch" 1
    check_has "FAIL store-doctor" "metadata version mismatch"
  fi

  # A registration whose root was deleted is stale; a separate existing root is
  # the resolved root, so the root check stays OK and the store check fails.
  if setup_store stale-id "$ROOT/stale-root"; then
    rm -rf "$ROOT/stale-root"
    mkdir -p "$ROOT/stale-other"
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-repo",
  "path": "$ROOT/stale-other",
  "store": "stale-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
    run_capture "$ROOT/stale-check.out" "$ROOT/stale-check.err" \
      "$helper" check
    assert_exit "store-check: stale store" 1
    check_has "OK root" "stale store keeps the resolved root available"
    check_has "FAIL store-registration" "stale store"
    check_has "FAIL store-doctor" "stale store"
  fi

  # Public and unknown visibility is a privacy refusal with exit 3; --strict
  # does not override it.
  if setup_store privacy-id "$ROOT/privacy-root"; then
    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/privacy-repo",
  "path": "$ROOT/privacy-root",
  "store": "privacy-id",
  "visibility": "public",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
    run_capture "$ROOT/public-check.out" "$ROOT/public-check.err" \
      "$helper" check
    assert_exit "store-check: public visibility" 3
    check_has "FAIL privacy" "public visibility"
    run_capture "$ROOT/public-strict.out" "$ROOT/public-strict.err" \
      "$helper" check --strict
    assert_exit "store-check: public visibility with --strict" 3

    write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/privacy-repo",
  "path": "$ROOT/privacy-root",
  "store": "privacy-id",
  "visibility": "unknown",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
    run_capture "$ROOT/unknown-check.out" "$ROOT/unknown-check.err" \
      "$helper" check
    assert_exit "store-check: unknown visibility" 3
    check_has "FAIL privacy" "unknown visibility"
  fi

  # A fallback with no store ID is exit 2, and an unsafe metadata ID is the same
  # usage error without ever passing the ID to the CLI.
  rm -f "$cfg"
  mkdir -p "$PROJECT/.drafting"
  run_capture "$ROOT/no-id.out" "$ROOT/no-id.err" "$helper" check
  assert_exit "store-check: missing store ID" 2
  check_has "FAIL store" "missing store ID"
  mkdir -p "$PROJECT/.drafting/.openspec-store"
  printf 'version: 1\nid: bad id\n' \
    >"$PROJECT/.drafting/.openspec-store/store.yaml"
  run_capture "$ROOT/bad-id.out" "$ROOT/bad-id.err" "$helper" check
  assert_exit "store-check: invalid store ID" 2
  check_has "FAIL store" "invalid store ID"
  if [ ! -e "$PROJECT/.devcontainer/drafting.json" ] &&
    [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "store-check: check writes no config or lock"
  else
    bad "store-check: check writes no config or lock"
  fi
}

case_init_remote() {
  new_isolated_root
  if ! make_remote_project; then
    bad "init-remote: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # --repo and --local are mutually exclusive, and the slug must be a safe
  # <owner>/<name>.
  run_capture "$ROOT/both.out" "$ROOT/both.err" \
    "$helper" init --repo acme/example --local "$ROOT/local"
  assert_exit "init-remote: --repo with --local" 2
  if [ ! -e "$cfg" ]; then
    pass "init-remote: mutual exclusion writes no config"
  else
    bad "init-remote: mutual exclusion writes no config"
  fi
  run_capture "$ROOT/slug.out" "$ROOT/slug.err" \
    "$helper" init --repo acme
  assert_exit "init-remote: invalid slug without a name" 2
  run_capture "$ROOT/slug2.out" "$ROOT/slug2.err" \
    "$helper" init --repo acme/example/extra
  assert_exit "init-remote: invalid slug with a second slash" 2
  if [ ! -e "$cfg" ]; then
    pass "init-remote: invalid slug writes no config"
  else
    bad "init-remote: invalid slug writes no config"
  fi

  # Public and unknown visibility refuse before any clone.
  make_remote_store_fixture acme/public-repo public-id
  : >"$STUB_REPO_LOG"
  run_capture "$ROOT/public.out" "$ROOT/public.err" \
    env STUB_VISIBILITY=public "$helper" init --repo acme/public-repo
  assert_exit "init-remote: public visibility" 3
  if [ -z "$RUN_STDOUT" ]; then
    pass "init-remote: public visibility writes nothing to stdout"
  else
    bad "init-remote: public visibility writes nothing to stdout (got '$RUN_STDOUT')"
  fi
  if [ ! -e "$REPO_ROOT/acme/public-repo" ] && [ ! -e "$cfg" ]; then
    pass "init-remote: public visibility clones nothing and writes no config"
  else
    bad "init-remote: public visibility clones nothing and writes no config"
  fi
  if grep -qx 'visibility acme/public-repo' "$STUB_REPO_LOG" &&
    ! grep -q '^clone ' "$STUB_REPO_LOG"; then
    pass "init-remote: public visibility checks visibility before clone"
  else
    bad "init-remote: public visibility checks visibility before clone"
  fi

  make_remote_store_fixture acme/unknown-repo unknown-id
  : >"$STUB_REPO_LOG"
  run_capture "$ROOT/unknown.out" "$ROOT/unknown.err" \
    env STUB_VISIBILITY=unknown "$helper" init --repo acme/unknown-repo
  assert_exit "init-remote: unknown visibility" 3
  if [ ! -e "$REPO_ROOT/acme/unknown-repo" ] && [ ! -e "$cfg" ]; then
    pass "init-remote: unknown visibility clones nothing and writes no config"
  else
    bad "init-remote: unknown visibility clones nothing and writes no config"
  fi

  # A clone failure exits 1 and writes no config.
  run_capture "$ROOT/clone-fail.out" "$ROOT/clone-fail.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/no-such-repo
  assert_exit "init-remote: clone failure" 1
  if [ ! -e "$cfg" ]; then
    pass "init-remote: clone failure writes no config"
  else
    bad "init-remote: clone failure writes no config"
  fi

  # A credential-bearing origin refuses with only the host on stderr.
  make_remote_store_fixture acme/cred-repo cred-id
  run_capture "$ROOT/cred.out" "$ROOT/cred.err" \
    env STUB_VISIBILITY=private STUB_CREDENTIAL_ORIGIN=1 \
    STUB_CREDENTIAL_URL="$(credential_url user synthetic-token example.invalid cred-repo.git)" \
    "$helper" init --repo acme/cred-repo
  assert_exit "init-remote: credential-bearing origin" 3
  if printf '%s\n' "$RUN_STDERR" | grep -qF 'example.invalid' &&
    ! printf '%s\n' "$RUN_STDERR" | grep -qE 'synthetic-token|user:'; then
    pass "init-remote: credential refusal prints only the host"
  else
    bad "init-remote: credential refusal prints only the host (got '$RUN_STDERR')"
  fi
  if [ -z "$RUN_STDOUT" ] && [ ! -e "$cfg" ]; then
    pass "init-remote: credential refusal writes no stdout and no config"
  else
    bad "init-remote: credential refusal writes no stdout and no config"
  fi

  # A clone with no origin exits 1 and writes no config.
  make_remote_store_fixture acme/no-origin-repo no-origin-id
  run_capture "$ROOT/no-origin.out" "$ROOT/no-origin.err" \
    env STUB_VISIBILITY=private STUB_MISSING_ORIGIN=1 \
    "$helper" init --repo acme/no-origin-repo
  assert_exit "init-remote: missing origin" 1
  if [ ! -e "$cfg" ]; then
    pass "init-remote: missing origin writes no config"
  else
    bad "init-remote: missing origin writes no config"
  fi

  # A private existing store: clone, register an unregistered store, write the
  # mode-600 config, and print only the root.
  make_remote_store_fixture acme/private-repo meta-id
  : >"$STUB_REPO_LOG"
  run_capture "$ROOT/private.out" "$ROOT/private.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/private-repo
  assert_exit "init-remote: private existing store" 0
  local private_root
  private_root="$(realpath -m -- "$REPO_ROOT/acme/private-repo")"
  if [ "$RUN_STDOUT" = "$private_root" ]; then
    pass "init-remote: success prints only the root on stdout"
  else
    bad "init-remote: success prints only the root on stdout (got '$RUN_STDOUT')"
  fi
  if grep -qx 'visibility acme/private-repo' "$STUB_REPO_LOG" &&
    grep -qx 'clone acme/private-repo' "$STUB_REPO_LOG"; then
    pass "init-remote: success checks visibility before cloning"
  else
    bad "init-remote: success checks visibility before cloning"
  fi
  if [ -f "$cfg" ]; then
    pass "init-remote: success writes a config"
  else
    bad "init-remote: success writes a config"
  fi
  assert_mode "init-remote: config is mode 600" "$cfg" 600
  assert_config_value "init-remote: config version" "$cfg" version 1
  assert_config_value "init-remote: config mode" "$cfg" mode remote
  assert_config_value "init-remote: config repo" "$cfg" repo acme/private-repo
  assert_config_value "init-remote: config path" "$cfg" path "$private_root"
  assert_config_value "init-remote: metadata ID wins" "$cfg" store meta-id
  assert_config_value "init-remote: config openspec_root" "$cfg" openspec_root openspec
  assert_config_value "init-remote: config visibility" "$cfg" visibility private
  assert_json_field "init-remote: layout docs default" "$cfg" layout.docs docs
  assert_json_field "init-remote: layout specs default" "$cfg" layout.specs openspec/specs
  assert_json_field "init-remote: layout changes default" "$cfg" layout.changes openspec/changes
  if printf '%s\n' "$(config_value "$cfg" verified_at)" |
    grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'; then
    pass "init-remote: verified_at is UTC ISO-8601"
  else
    bad "init-remote: verified_at is UTC ISO-8601"
  fi
  if doctor_healthy meta-id; then
    pass "init-remote: registered store doctor is healthy"
  else
    bad "init-remote: registered store doctor is healthy"
  fi

  # --store works on a metadata-free healthy OpenSpec root.
  make_remote_plain_fixture acme/plain-repo openspec
  rm -f -- "$cfg"
  run_capture "$ROOT/plain.out" "$ROOT/plain.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/plain-repo --store cli-id
  assert_exit "init-remote: --store on a metadata-free root" 0
  assert_config_value "init-remote: explicit store ID is written" "$cfg" store cli-id
  if grep -qx 'id: cli-id' \
    "$REPO_ROOT/acme/plain-repo/.openspec-store/store.yaml" 2>/dev/null; then
    pass "init-remote: --store ID is written to metadata"
  else
    bad "init-remote: --store ID is written to metadata"
  fi
  if doctor_healthy cli-id; then
    pass "init-remote: --store doctor is healthy"
  else
    bad "init-remote: --store doctor is healthy"
  fi

  # An invalid metadata ID is a usage error and writes no config.
  make_remote_metadata_fixture acme/bad-id-repo 'bad id'
  rm -f -- "$cfg"
  run_capture "$ROOT/bad-id.out" "$ROOT/bad-id.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/bad-id-repo
  assert_exit "init-remote: invalid metadata ID" 2
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'invalid ID'; then
    pass "init-remote: invalid metadata ID names the reason"
  else
    bad "init-remote: invalid metadata ID names the reason (got '$RUN_STDERR')"
  fi
  if [ ! -e "$cfg" ]; then
    pass "init-remote: invalid metadata ID writes no config"
  else
    bad "init-remote: invalid metadata ID writes no config"
  fi

  # Committed metadata is authoritative; a conflicting --store is refused.
  rm -rf -- "$REPO_ROOT/acme/private-repo"
  rm -f -- "$cfg"
  run_capture "$ROOT/mismatch.out" "$ROOT/mismatch.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/private-repo \
    --store other-id
  assert_exit "init-remote: mismatched --store" 1
  if [ ! -e "$cfg" ]; then
    pass "init-remote: mismatched --store writes no config"
  else
    bad "init-remote: mismatched --store writes no config"
  fi
}

case_init_store() {
  new_isolated_root
  if ! make_remote_project; then
    bad "init-store: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # A rootless clone without --init-store fails, writes no config, and creates
  # no openspec/ directory.
  make_remote_plain_fixture acme/rootless-repo
  run_capture "$ROOT/rootless.out" "$ROOT/rootless.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/rootless-repo
  assert_exit "init-store: rootless without --init-store" 1
  if [ ! -e "$cfg" ] && [ ! -e "$REPO_ROOT/acme/rootless-repo/openspec" ]; then
    pass "init-store: rootless without --init-store creates no root or config"
  else
    bad "init-store: rootless without --init-store creates no root or config"
  fi

  # --init-store creates and registers the root with metadata version 1. The
  # refused clone left a destination behind; a retry starts from a clean tree.
  rm -rf -- "$REPO_ROOT/acme/rootless-repo"
  run_capture "$ROOT/store.out" "$ROOT/store.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/rootless-repo --init-store
  assert_exit "init-store: --init-store" 0
  local rootless_root
  rootless_root="$(realpath -m -- "$REPO_ROOT/acme/rootless-repo")"
  if [ "$RUN_STDOUT" = "$rootless_root" ]; then
    pass "init-store: --init-store prints only the root"
  else
    bad "init-store: --init-store prints only the root (got '$RUN_STDOUT')"
  fi
  if [ -f "$rootless_root/openspec/config.yaml" ]; then
    pass "init-store: --init-store creates the OpenSpec root"
  else
    bad "init-store: --init-store creates the OpenSpec root"
  fi
  if grep -qx 'version: 1' \
    "$rootless_root/.openspec-store/store.yaml" 2>/dev/null &&
    grep -qx 'id: rootless-repo' \
    "$rootless_root/.openspec-store/store.yaml" 2>/dev/null; then
    pass "init-store: metadata is version 1 with the repository name"
  else
    bad "init-store: metadata is version 1 with the repository name"
  fi
  if [ -f "$cfg" ]; then
    pass "init-store: --init-store writes a config"
  else
    bad "init-store: --init-store writes a config"
  fi
  assert_mode "init-store: config is mode 600" "$cfg" 600
  assert_config_value "init-store: config mode" "$cfg" mode remote
  assert_config_value "init-store: config store" "$cfg" store rootless-repo
  if doctor_healthy rootless-repo; then
    pass "init-store: doctor is healthy"
  else
    bad "init-store: doctor is healthy"
  fi

  # A metadata version other than 1 is refused.
  make_remote_metadata_fixture acme/version-repo version-id 2
  rm -f -- "$cfg"
  run_capture "$ROOT/version.out" "$ROOT/version.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/version-repo --init-store
  assert_exit "init-store: version-2 metadata" 1
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'unsupported version'; then
    pass "init-store: version-2 metadata names the reason"
  else
    bad "init-store: version-2 metadata names the reason (got '$RUN_STDERR')"
  fi
  if [ ! -e "$cfg" ]; then
    pass "init-store: version-2 metadata writes no config"
  else
    bad "init-store: version-2 metadata writes no config"
  fi

  # A registration conflict leaves no config, even after a successful init.
  make_remote_store_fixture acme/dup-holder dup-id
  openspec store register "$(fixture_work_dir acme/dup-holder)" \
    --id dup-id --yes --json >/dev/null 2>&1
  make_remote_plain_fixture acme/dup-rootless
  rm -f -- "$cfg"
  run_capture "$ROOT/dup.out" "$ROOT/dup.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/dup-rootless \
    --init-store --store dup-id
  assert_exit "init-store: registration conflict" 1
  if [ ! -e "$cfg" ]; then
    pass "init-store: registration conflict writes no config"
  else
    bad "init-store: registration conflict writes no config"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qF "$(fixture_work_dir acme/dup-holder)"; then
    pass "init-store: registration conflict names the existing path"
  else
    bad "init-store: registration conflict names the existing path"
  fi
}

case_ensure_layout() {
  new_isolated_root
  if ! make_remote_project; then
    bad "ensure-layout: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local clone_root config_before tree_before tree_after

  # The default layout: every directory is created, an existing file survives,
  # and a second run changes nothing.
  make_remote_store_fixture acme/layout-repo layout-id
  clone_root="$(clone_remote_fixture acme/layout-repo)"
  mkdir -p "$clone_root/docs"
  printf 'keep me\n' >"$clone_root/docs/keep.txt"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/layout-repo",
  "path": "$clone_root",
  "store": "layout-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/layout.out" "$ROOT/layout.err" "$helper" ensure
  assert_exit "ensure-layout: default layout succeeds" 0
  if [ "$RUN_STDOUT" = "$clone_root" ]; then
    pass "ensure-layout: prints only the root on stdout"
  else
    bad "ensure-layout: prints only the root on stdout (got '$RUN_STDOUT')"
  fi
  local dir
  for dir in docs openspec/specs openspec/changes issues ledger; do
    if [ -d "$clone_root/$dir" ]; then
      pass "ensure-layout: creates $dir"
    else
      bad "ensure-layout: creates $dir"
    fi
  done
  if [ "$(cat "$clone_root/docs/keep.txt" 2>/dev/null)" = "keep me" ]; then
    pass "ensure-layout: existing file survives"
  else
    bad "ensure-layout: existing file survives"
  fi
  if doctor_healthy layout-id; then
    pass "ensure-layout: unregistered store is registered"
  else
    bad "ensure-layout: unregistered store is registered"
  fi
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "ensure-layout: an existing clone leaves the config untouched"
  else
    bad "ensure-layout: an existing clone leaves the config untouched"
  fi
  tree_before="$(find "$clone_root" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  run_capture "$ROOT/layout2.out" "$ROOT/layout2.err" "$helper" ensure
  assert_exit "ensure-layout: second run is idempotent" 0
  tree_after="$(find "$clone_root" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  if [ "$tree_before" = "$tree_after" ]; then
    pass "ensure-layout: second run creates nothing new"
  else
    bad "ensure-layout: second run creates nothing new"
  fi

  # A layout override is honored.
  make_remote_store_fixture acme/custom-repo custom-id
  local custom_root
  custom_root="$(clone_remote_fixture acme/custom-repo)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/custom-repo",
  "path": "$custom_root",
  "store": "custom-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z",
  "layout": {
    "docs": "documents",
    "specs": "specs-store",
    "changes": "changes-store",
    "issues": "tickets",
    "ledger": "evidence"
  }
}
JSON
  run_capture "$ROOT/custom.out" "$ROOT/custom.err" "$helper" ensure
  assert_exit "ensure-layout: custom layout succeeds" 0
  for dir in documents specs-store changes-store tickets evidence; do
    if [ -d "$custom_root/$dir" ]; then
      pass "ensure-layout: honors custom $dir"
    else
      bad "ensure-layout: honors custom $dir"
    fi
  done
  if [ ! -e "$custom_root/docs" ] && [ ! -e "$custom_root/issues" ] &&
    [ ! -e "$custom_root/ledger" ]; then
    pass "ensure-layout: custom layout does not create defaults"
  else
    bad "ensure-layout: custom layout does not create defaults"
  fi

  # A local root that exists is registered and receives the layout.
  local local_root="$ROOT/local-root"
  openspec store setup local-id --path "$local_root" --no-init-git --json >/dev/null
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$local_root",
  "store": "local-id",
  "visibility": "local-only"
}
JSON
  run_capture "$ROOT/local.out" "$ROOT/local.err" "$helper" ensure
  assert_exit "ensure-layout: local root succeeds" 0
  if [ "$RUN_STDOUT" = "$local_root" ]; then
    pass "ensure-layout: local root prints only the root"
  else
    bad "ensure-layout: local root prints only the root (got '$RUN_STDOUT')"
  fi
  if [ -d "$local_root/docs" ] && [ -d "$local_root/issues" ] &&
    [ -d "$local_root/ledger" ]; then
    pass "ensure-layout: local root receives the layout"
  else
    bad "ensure-layout: local root receives the layout"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qi 'local-only'; then
    pass "ensure-layout: local root warns local-only"
  else
    bad "ensure-layout: local root warns local-only"
  fi

  # A missing remote clone is cloned after a fresh visibility check. Public
  # visibility refuses and creates nothing; private clones and refreshes the
  # verification stamp.
  make_remote_store_fixture acme/missing-clone missing-id
  local missing_root="$REPO_ROOT/acme/missing-clone"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/missing-clone",
  "path": "$missing_root",
  "store": "missing-id",
  "visibility": "private",
  "verified_at": "2020-01-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/missing-public.out" "$ROOT/missing-public.err" \
    env STUB_VISIBILITY=public "$helper" ensure
  assert_exit "ensure-layout: missing remote public visibility" 3
  if [ ! -e "$missing_root" ] &&
    [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "ensure-layout: public visibility clones nothing and keeps the config"
  else
    bad "ensure-layout: public visibility clones nothing and keeps the config"
  fi
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" \
    env STUB_VISIBILITY=private "$helper" ensure
  assert_exit "ensure-layout: missing private remote clone" 0
  if [ "$RUN_STDOUT" = "$missing_root" ] && [ -d "$missing_root" ]; then
    pass "ensure-layout: missing remote clone is created and printed"
  else
    bad "ensure-layout: missing remote clone is created and printed"
  fi
  if doctor_healthy missing-id; then
    pass "ensure-layout: cloned remote store doctor is healthy"
  else
    bad "ensure-layout: cloned remote store doctor is healthy"
  fi
  if [ "$(config_value "$cfg" verified_at)" != "2020-01-01T00:00:00Z" ] &&
    printf '%s\n' "$(config_value "$cfg" verified_at)" |
    grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'; then
    pass "ensure-layout: a fresh visibility check refreshes verified_at"
  else
    bad "ensure-layout: a fresh visibility check refreshes verified_at"
  fi

  # The fallback is created mode 700, is idempotent, and is repaired to 700.
  local fb_project="$ROOT/fallback-project"
  if ! make_git_project "$fb_project" 1; then
    bad "ensure-layout: fallback project fixture is created"
    return 0
  fi
  local fb_helper="$fb_project/.devcontainer/bin/drafting"
  local fb="$fb_project/.drafting"
  local fb_id
  fb_id="$(expected_fallback_id "$fb_project")"
  run_capture "$ROOT/fb.out" "$ROOT/fb.err" "$fb_helper" ensure
  assert_exit "ensure-layout: fallback succeeds" 0
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$fb")" ]; then
    pass "ensure-layout: fallback prints only the root"
  else
    bad "ensure-layout: fallback prints only the root (got '$RUN_STDOUT')"
  fi
  assert_mode "ensure-layout: fallback is mode 700" "$fb" 700
  for dir in docs openspec/specs openspec/changes issues ledger; do
    if [ -d "$fb/$dir" ]; then
      pass "ensure-layout: fallback creates $dir"
    else
      bad "ensure-layout: fallback creates $dir"
    fi
  done
  local word
  for word in local-only unbacked unsynced; do
    if printf '%s\n' "$RUN_STDERR" | grep -qi -- "$word"; then
      pass "ensure-layout: fallback warning mentions $word"
    else
      bad "ensure-layout: fallback warning mentions $word"
    fi
  done
  if doctor_healthy "$fb_id"; then
    pass "ensure-layout: fallback doctor is healthy"
  else
    bad "ensure-layout: fallback doctor is healthy"
  fi
  tree_before="$(find "$fb" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  run_capture "$ROOT/fb2.out" "$ROOT/fb2.err" "$fb_helper" ensure
  assert_exit "ensure-layout: second fallback run" 0
  tree_after="$(find "$fb" -mindepth 1 -printf '%P\n' | sort | sha256sum)"
  if [ "$tree_before" = "$tree_after" ]; then
    pass "ensure-layout: second fallback run creates nothing new"
  else
    bad "ensure-layout: second fallback run creates nothing new"
  fi
  chmod 755 "$fb"
  run_capture "$ROOT/fb3.out" "$ROOT/fb3.err" "$fb_helper" ensure
  assert_exit "ensure-layout: fallback repair run" 0
  assert_mode "ensure-layout: fallback is repaired to mode 700" "$fb" 700

  # An unignored fallback refuses before creating anything.
  local bad_project="$ROOT/unignored-project"
  if ! make_git_project "$bad_project" 0; then
    bad "ensure-layout: unignored project fixture is created"
    return 0
  fi
  run_capture "$ROOT/bad.out" "$ROOT/bad.err" \
    "$bad_project/.devcontainer/bin/drafting" ensure
  assert_exit "ensure-layout: unignored fallback" 1
  if [ ! -e "$bad_project/.drafting" ] &&
    [ ! -e "$bad_project/.devcontainer/drafting.json" ] &&
    [ ! -e "$bad_project/.devcontainer/.drafting.lock" ]; then
    pass "ensure-layout: unignored fallback creates nothing"
  else
    bad "ensure-layout: unignored fallback creates nothing"
  fi
}

case_ensure_store() {
  new_isolated_root
  if ! make_remote_project; then
    bad "ensure-store: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local clone_root config_before

  # An unregistered healthy store is registered.
  make_remote_store_fixture acme/ensure-repo ensure-id
  clone_root="$(clone_remote_fixture acme/ensure-repo)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-repo",
  "path": "$clone_root",
  "store": "ensure-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/ensure.out" "$ROOT/ensure.err" "$helper" ensure
  assert_exit "ensure-store: unregistered store" 0
  if doctor_healthy ensure-id; then
    pass "ensure-store: unregistered store is registered and healthy"
  else
    bad "ensure-store: unregistered store is registered and healthy"
  fi

  # A stale registry entry whose path is gone is unregistered and registered at
  # the resolved path.
  local stale_old="$ROOT/stale-old"
  openspec store setup stale-id --path "$stale_old" --no-init-git --json >/dev/null
  rm -rf -- "$stale_old"
  make_remote_metadata_fixture acme/stale-repo stale-id
  local stale_root
  stale_root="$(clone_remote_fixture acme/stale-repo)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-repo",
  "path": "$stale_root",
  "store": "stale-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/stale.out" "$ROOT/stale.err" "$helper" ensure
  assert_exit "ensure-store: stale registry repair" 0
  if doctor_healthy stale-id; then
    pass "ensure-store: stale registry entry is repaired"
  else
    bad "ensure-store: stale registry entry is repaired"
  fi
  if openspec store list --json 2>/dev/null | python3 -c '
import json
import os
import sys

identifier = sys.argv[1]
expected = os.path.realpath(sys.argv[2])
data = json.load(sys.stdin)
for store in data.get("stores", []):
    if store.get("id") == identifier:
        if os.path.realpath(store.get("root") or "") == expected:
            sys.exit(0)
        sys.exit(1)
sys.exit(1)
' stale-id "$stale_root"; then
    pass "ensure-store: repaired registration points at the resolved path"
  else
    bad "ensure-store: repaired registration points at the resolved path"
  fi

  # A duplicate ID at another existing path refuses, names both paths, and
  # leaves the config untouched.
  local holder="$ROOT/dup-holder"
  openspec store setup dup-id --path "$holder" --no-init-git --json >/dev/null
  make_remote_metadata_fixture acme/dup-clone dup-id
  local dup_root
  dup_root="$(clone_remote_fixture acme/dup-clone)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/dup-clone",
  "path": "$dup_root",
  "store": "dup-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/dup.out" "$ROOT/dup.err" "$helper" ensure
  assert_exit "ensure-store: duplicate ID" 1
  if printf '%s\n' "$RUN_STDERR" | grep -qF "$holder" &&
    printf '%s\n' "$RUN_STDERR" | grep -qF "$dup_root"; then
    pass "ensure-store: duplicate error names both paths"
  else
    bad "ensure-store: duplicate error names both paths (got '$RUN_STDERR')"
  fi
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "ensure-store: duplicate ID leaves the config untouched"
  else
    bad "ensure-store: duplicate ID leaves the config untouched"
  fi

  # An unhealthy registered store exits 1 and leaves the config untouched.
  make_remote_metadata_fixture acme/unhealthy-repo unhealthy-id
  local unhealthy_root
  unhealthy_root="$(clone_remote_fixture acme/unhealthy-repo)"
  openspec store register "$unhealthy_root" --id unhealthy-id --yes --json \
    >/dev/null 2>&1
  rm -f -- "$unhealthy_root/openspec/config.yaml"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/unhealthy-repo",
  "path": "$unhealthy_root",
  "store": "unhealthy-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  config_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/unhealthy.out" "$ROOT/unhealthy.err" "$helper" ensure
  assert_exit "ensure-store: unhealthy store" 1
  if [ "$config_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "ensure-store: unhealthy store leaves the config untouched"
  else
    bad "ensure-store: unhealthy store leaves the config untouched"
  fi
}

case_redaction() {
  new_isolated_root
  if ! make_remote_project; then
    bad "redaction: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local token="ghp_$(printf 'S%.0s' $(seq 1 24))"
  local auth_word="Authorization"
  local begin="$(printf -- '-----BEGIN')"
  local redacted

  # The central function strips token shapes, Authorization and Bearer values,
  # URL userinfo, and private-key blocks.
  if redacted="$(printf '%s\n' \
    "fatal: $auth_word: Bearer $token $(credential_url user "$token" example.invalid repo.git)" \
    "$begin RSA PRIVATE KEY----- $token -----END RSA PRIVATE KEY-----" |
    bash -c 'source "$1"; redact_text' _ "$helper" 2>/dev/null)"; then
    pass "redaction: redact_text exists and succeeds"
  else
    bad "redaction: redact_text exists and succeeds"
    redacted=""
  fi
  if printf '%s\n' "$redacted" | grep -Eq 'ghp_[A-Za-z0-9]{20,}'; then
    bad "redaction: redact_text removes token shapes"
  else
    pass "redaction: redact_text removes token shapes"
  fi
  assert_no_credentials "redaction: redact_text output" "$redacted" "$token"

  # Cloud key IDs, GitLab personal access tokens, and generic scp-like userinfo
  # are redacted too, while a normal SSH origin keeps its user and host.
  local cloud="AKIA$(printf 'A%.0s' $(seq 1 16))"
  local gitlab="glpat-$(printf 'G%.0s' $(seq 1 22))"
  local scp_secret="user:synthetic-scp-secret@example.invalid:acme/repo.git"
  local scp_plain="git@example.invalid:acme/repo.git"
  local extra=""
  if extra="$(printf '%s\n%s\n%s\n%s\n' \
    "$cloud" "$gitlab" "$scp_secret" "$scp_plain" |
    bash -c 'source "$1"; redact_text' _ "$helper" 2>/dev/null)"; then
    pass "redaction: redact_text handles cloud, GitLab, and scp-like text"
  else
    bad "redaction: redact_text handles cloud, GitLab, and scp-like text"
  fi
  local secret
  for secret in "$cloud" "$gitlab" "synthetic-scp-secret"; do
    if printf '%s\n' "$extra" | grep -qF -- "$secret"; then
      bad "redaction: redact_text removes $secret"
    else
      pass "redaction: redact_text removes $secret"
    fi
  done
  if printf '%s\n' "$extra" | grep -qF -- "$scp_plain"; then
    pass "redaction: normal scp-like origin is preserved"
  else
    bad "redaction: normal scp-like origin is preserved (got '$extra')"
  fi
  if printf '%s\n' "$extra" | grep -qF -- "example.invalid:acme/repo.git"; then
    pass "redaction: scp-like host and path survive redaction"
  else
    bad "redaction: scp-like host and path survive redaction (got '$extra')"
  fi

  # A failing OpenSpec stub emits a token, an Authorization header, a token URL,
  # and an environment token; the helper must relay none of them.
  local fakebin="$ROOT/fakebin"
  local fake_auth="$auth_word: Bearer $token"
  local fake_url
  fake_url="$(credential_url user "$token" example.invalid repo.git)"
  mkdir -p "$fakebin"
  cat >"$fakebin/openspec" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  --version) printf '2.1.1\n'; exit 0 ;;
  store)
    case "\${2:-}" in
      list) printf '{"stores":[],"status":[]}\n'; exit 0 ;;
      doctor) printf '{"stores":[],"status":[]}\n'; exit 0 ;;
      setup)
        printf 'fatal: %s\n' '$fake_auth' >&2
        printf 'env token: %s\n' "\${GITHUB_TOKEN:-}" >&2
        printf 'url: %s\n' '$fake_url' >&2
        exit 1
        ;;
    esac
    ;;
esac
exit 1
EOF
  chmod 700 "$fakebin/openspec"
  run_capture "$ROOT/redact-relay.out" "$ROOT/redact-relay.err" \
    env PATH="$fakebin:$PATH" GITHUB_TOKEN="$token" "$helper" ensure
  assert_exit "redaction: stub setup failure" 1
  if [ -n "$RUN_STDERR" ]; then
    pass "redaction: stub failure produces a diagnostic"
  else
    bad "redaction: stub failure produces a diagnostic"
  fi
  assert_no_credentials "redaction: relayed stub error" \
    "$RUN_STDERR$RUN_STDOUT" "$token"
  assert_mentions "redaction: relayed stub error" "$RUN_STDERR" "failed to set up fallback store"

  # A configured remote root that is a symlink exits 2 with no writes.
  local real_clone="$ROOT/real-clone"
  mkdir -p "$real_clone"
  local link_root="$ROOT/link-root"
  ln -s "$real_clone" "$link_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/symlink-repo",
  "path": "$link_root",
  "store": "symlink-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/link.out" "$ROOT/link.err" "$helper" path
  assert_exit "redaction: symlinked remote root" 2
  assert_mentions "redaction: symlinked remote root" "$RUN_STDERR" "symlink"
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "redaction: symlinked remote root writes no config"
  else
    bad "redaction: symlinked remote root writes no config"
  fi
  run_capture "$ROOT/link-ensure.out" "$ROOT/link-ensure.err" "$helper" ensure
  assert_exit "redaction: symlinked remote root is refused by ensure" 2
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$real_clone/docs" ]; then
    pass "redaction: symlinked remote root ensure writes nothing"
  else
    bad "redaction: symlinked remote root ensure writes nothing"
  fi

  # A configured local root that is a symlink exits 2.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "local",
  "path": "$link_root",
  "store": "symlink-local-id",
  "visibility": "local-only"
}
JSON
  run_capture "$ROOT/link-local.out" "$ROOT/link-local.err" "$helper" status
  assert_exit "redaction: symlinked local root" 2
  assert_mentions "redaction: symlinked local root" "$RUN_STDERR" "symlink"
  local local_cfg_before
  local_cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/link-local-path.out" "$ROOT/link-local-path.err" \
    "$helper" path
  assert_exit "redaction: symlinked local root via path" 2
  if [ "$local_cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$real_clone/docs" ]; then
    pass "redaction: symlinked local root writes nothing"
  else
    bad "redaction: symlinked local root writes nothing"
  fi

  # A default remote root that is a symlink exits 2 before realpath resolves it.
  mkdir -p "$REPO_ROOT/acme"
  ln -s "$real_clone" "$REPO_ROOT/acme/symlink-default"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/symlink-default",
  "store": "symlink-default-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  local default_cfg_before
  default_cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/link-default.out" "$ROOT/link-default.err" "$helper" path
  assert_exit "redaction: symlinked default remote root" 2
  assert_mentions "redaction: symlinked default remote root" "$RUN_STDERR" "symlink"
  if [ "$default_cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$real_clone/docs" ]; then
    pass "redaction: symlinked default remote root writes nothing"
  else
    bad "redaction: symlinked default remote root writes nothing"
  fi

  # A symlinked fallback root exits 2 and writes no config.
  local fb_project="$ROOT/symlink-fallback-project"
  if ! make_git_project "$fb_project" 1; then
    bad "redaction: symlinked fallback project exists"
    return 0
  fi
  ln -s "$real_clone" "$fb_project/.drafting"
  run_capture "$ROOT/link-fb.out" "$ROOT/link-fb.err" \
    "$fb_project/.devcontainer/bin/drafting" path
  assert_exit "redaction: symlinked fallback root" 2
  assert_mentions "redaction: symlinked fallback root" "$RUN_STDERR" "symlink"
  if [ ! -e "$fb_project/.devcontainer/drafting.json" ]; then
    pass "redaction: symlinked fallback root writes no config"
  else
    bad "redaction: symlinked fallback root writes no config"
  fi

  # A layout value containing '..' is refused as a config error.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/layout-dotdot",
  "path": "$real_clone",
  "store": "layout-dotdot-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z",
  "layout": {"docs": "../escape"}
}
JSON
  run_capture "$ROOT/dotdot.out" "$ROOT/dotdot.err" "$helper" path --docs
  assert_exit "redaction: layout value with .." 2
  assert_mentions "redaction: layout value with .." "$RUN_STDERR" "must not contain '..'"

  # A layout subpath symlink that escapes the root exits 2 for path, status,
  # and check. A missing subpath stays a warning.
  local escape_root="$ROOT/escape-root"
  mkdir -p "$escape_root/docs"
  local outside="$ROOT/outside-layout"
  mkdir -p "$outside"
  rmdir "$escape_root/docs"
  ln -s "$outside" "$escape_root/docs"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/escape-layout",
  "path": "$escape_root",
  "store": "escape-layout-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/escape-path.out" "$ROOT/escape-path.err" "$helper" path --docs
  assert_exit "redaction: escaping layout symlink via path" 2
  assert_mentions "redaction: escaping layout symlink via path" "$RUN_STDERR" "escapes"
  run_capture "$ROOT/escape-status.out" "$ROOT/escape-status.err" "$helper" status
  assert_exit "redaction: escaping layout symlink via status" 2
  assert_mentions "redaction: escaping layout symlink via status" "$RUN_STDERR" "escapes"
  run_capture "$ROOT/escape-check.out" "$ROOT/escape-check.err" "$helper" check
  assert_exit "redaction: escaping layout symlink via check" 2
  assert_mentions "redaction: escaping layout symlink via check" "$RUN_STDERR" "escapes"

  # Missing layout subpaths are warnings, not failures.
  local missing_root="$ROOT/missing-layout-root"
  mkdir -p "$missing_root"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/missing-layout",
  "path": "$missing_root",
  "store": "missing-layout-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/missing-layout.out" "$ROOT/missing-layout.err" "$helper" status
  assert_exit "redaction: missing layout subpath stays a warning" 0
  assert_mentions "redaction: missing layout subpath stays a warning" \
    "$RUN_STDERR" "does not exist"

  # A clone destination returned by the sibling repo helper as a symlink is
  # refused before realpath and writes no config or layout.
  if make_remote_store_fixture acme/symlink-clone symlink-clone-id; then
    rm -f -- "$cfg"
    run_capture "$ROOT/link-clone.out" "$ROOT/link-clone.err" \
      env STUB_VISIBILITY=private STUB_CLONE_SYMLINK=1 \
      "$helper" init --repo acme/symlink-clone
    assert_exit "redaction: symlinked clone root" 2
    assert_mentions "redaction: symlinked clone root" "$RUN_STDERR" "symlink"
    if [ ! -e "$cfg" ] && [ ! -e "$REPO_ROOT/acme/symlink-clone/docs" ]; then
      pass "redaction: symlinked clone root writes no config or layout"
    else
      bad "redaction: symlinked clone root writes no config or layout"
    fi
  else
    bad "redaction: symlinked clone fixture is created"
  fi

  # The helper never reads the machine registry or sources store metadata.
  if ! grep -q 'registry.yaml' "$helper"; then
    pass "redaction: helper does not read registry.yaml"
  else
    bad "redaction: helper does not read registry.yaml"
  fi
  if ! grep -q 'XDG_DATA_HOME' "$helper"; then
    pass "redaction: helper does not read XDG_DATA_HOME"
  else
    bad "redaction: helper does not read XDG_DATA_HOME"
  fi
  if ! grep -q 'stores/registry' "$helper"; then
    pass "redaction: helper does not read the stores registry path"
  else
    bad "redaction: helper does not read the stores registry path"
  fi
  if ! grep -Eq '(^|[[:space:]])(source|\.)[[:space:]"]*[^[:space:]]*store\.yaml' "$helper"; then
    pass "redaction: helper does not source store.yaml"
  else
    bad "redaction: helper does not source store.yaml"
  fi
}

case_credential_origin() {
  new_isolated_root
  if ! make_remote_project; then
    bad "credential-origin: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local token="ghp_$(printf 'C%.0s' $(seq 1 24))"

  # A scheme URL with user:token and a port exits 3, prints only the host, and
  # writes no config. The port must be stripped too.
  make_remote_store_fixture acme/cred-port cred-port-id
  run_capture "$ROOT/cred-port.out" "$ROOT/cred-port.err" \
    env STUB_VISIBILITY=private \
    STUB_ORIGIN_URL="$(credential_url user "$token" example.invalid:8443 acme/cred-port.git)" \
    "$helper" init --repo acme/cred-port
  assert_exit "credential-origin: URL with userinfo and port" 3
  assert_mentions "credential-origin: URL with userinfo and port" \
    "$RUN_STDERR" "example.invalid"
  assert_no_credentials "credential-origin: URL with userinfo and port" \
    "$RUN_STDERR$RUN_STDOUT" "$token"
  if printf '%s\n' "$RUN_STDERR" | grep -q '8443'; then
    bad "credential-origin: URL refusal strips the port"
  else
    pass "credential-origin: URL refusal strips the port"
  fi
  if [ -z "$RUN_STDOUT" ] && [ ! -e "$cfg" ]; then
    pass "credential-origin: URL refusal writes no config"
  else
    bad "credential-origin: URL refusal writes no config"
  fi

  # A scp-like origin with user:token is refused as well.
  make_remote_store_fixture acme/cred-scp cred-scp-id
  run_capture "$ROOT/cred-scp.out" "$ROOT/cred-scp.err" \
    env STUB_VISIBILITY=private \
    STUB_ORIGIN_URL="user:$token@example.invalid:acme/cred-scp.git" \
    "$helper" init --repo acme/cred-scp
  assert_exit "credential-origin: scp-like userinfo" 3
  assert_mentions "credential-origin: scp-like userinfo" "$RUN_STDERR" "example.invalid"
  assert_no_credentials "credential-origin: scp-like userinfo" \
    "$RUN_STDERR$RUN_STDOUT" "$token"
  if [ ! -e "$cfg" ]; then
    pass "credential-origin: scp-like refusal writes no config"
  else
    bad "credential-origin: scp-like refusal writes no config"
  fi

  # Ordinary SSH origins stay allowed, including a URL port and scp-like form.
  make_remote_store_fixture acme/ssh-url ssh-url-id
  run_capture "$ROOT/ssh-url.out" "$ROOT/ssh-url.err" \
    env STUB_VISIBILITY=private \
    STUB_ORIGIN_URL="ssh://git@example.invalid:2222/acme/ssh-url.git" \
    "$helper" init --repo acme/ssh-url
  assert_exit "credential-origin: SSH URL stays allowed" 0
  assert_config_value "credential-origin: SSH URL writes config" "$cfg" repo acme/ssh-url
  rm -f -- "$cfg"

  make_remote_store_fixture acme/ssh-scp ssh-scp-id
  run_capture "$ROOT/ssh-scp.out" "$ROOT/ssh-scp.err" \
    env STUB_VISIBILITY=private \
    STUB_ORIGIN_URL="git@example.invalid:acme/ssh-scp.git" \
    "$helper" init --repo acme/ssh-scp
  assert_exit "credential-origin: scp-like SSH stays allowed" 0
  assert_config_value "credential-origin: scp-like SSH writes config" "$cfg" repo acme/ssh-scp
  rm -f -- "$cfg"

  # ensure on an existing clone with a credential-bearing origin exits 3, writes
  # no config, creates no layout, and leaves the store unregistered.
  make_remote_metadata_fixture acme/ensure-cred ensure-cred-id
  local cred_root
  cred_root="$(clone_remote_fixture acme/ensure-cred)"
  git -C "$cred_root" remote set-url origin \
    "$(credential_url user "$token" example.invalid:8443 acme/ensure-cred.git)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-cred",
  "path": "$cred_root",
  "store": "ensure-cred-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/ensure-cred.out" "$ROOT/ensure-cred.err" "$helper" ensure
  assert_exit "credential-origin: ensure existing URL clone" 3
  assert_mentions "credential-origin: ensure existing URL clone" \
    "$RUN_STDERR" "example.invalid"
  assert_no_credentials "credential-origin: ensure existing URL clone" \
    "$RUN_STDERR$RUN_STDOUT" "$token"
  if printf '%s\n' "$RUN_STDERR" | grep -q '8443'; then
    bad "credential-origin: ensure refusal strips the port"
  else
    pass "credential-origin: ensure refusal strips the port"
  fi
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$cred_root/docs" ]; then
    pass "credential-origin: ensure refusal writes no config or layout"
  else
    bad "credential-origin: ensure refusal writes no config or layout"
  fi
  assert_registration "credential-origin: ensure refusal leaves the store unregistered" \
    ensure-cred-id unregistered

  # status reports a credential-bearing origin as a warning, never a crash, and
  # never echoes the credential.
  run_capture "$ROOT/ensure-cred-status.out" "$ROOT/ensure-cred-status.err" \
    "$helper" status
  assert_exit "credential-origin: status with a bad origin" 0
  assert_mentions "credential-origin: status with a bad origin" \
    "$RUN_STDERR" "credentials"
  assert_no_credentials "credential-origin: status with a bad origin" \
    "$RUN_STDERR$RUN_STDOUT" "$token"

  # ensure on an existing scp-like credential origin is refused too.
  make_remote_metadata_fixture acme/ensure-scp ensure-scp-id
  local scp_root
  scp_root="$(clone_remote_fixture acme/ensure-scp)"
  git -C "$scp_root" remote set-url origin \
    "user:$token@example.invalid:acme/ensure-scp.git"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/ensure-scp",
  "path": "$scp_root",
  "store": "ensure-scp-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/ensure-scp.out" "$ROOT/ensure-scp.err" "$helper" ensure
  assert_exit "credential-origin: ensure existing scp clone" 3
  assert_no_credentials "credential-origin: ensure existing scp clone" \
    "$RUN_STDERR$RUN_STDOUT" "$token"
  if [ ! -e "$scp_root/docs" ]; then
    pass "credential-origin: scp refusal creates no layout"
  else
    bad "credential-origin: scp refusal creates no layout"
  fi

  # F1: an env-selected existing clone must verify visibility. Public and
  # unknown refuse before registering or materializing; private proceeds.
  make_remote_store_fixture acme/env-selected env-selected-id
  local env_root
  env_root="$(clone_remote_fixture acme/env-selected)"
  rm -f -- "$cfg"
  run_capture "$ROOT/env-public.out" "$ROOT/env-public.err" \
    env DRAFTING_REPO=acme/env-selected STUB_VISIBILITY=public "$helper" ensure
  assert_exit "credential-origin: env-selected public visibility" 3
  if [ ! -e "$env_root/docs" ] && [ ! -e "$env_root/issues" ] &&
    [ ! -e "$env_root/ledger" ] && [ ! -e "$cfg" ]; then
    pass "credential-origin: env-selected public materializes nothing"
  else
    bad "credential-origin: env-selected public materializes nothing"
  fi
  assert_registration "credential-origin: env-selected public stays unregistered" \
    env-selected-id unregistered

  run_capture "$ROOT/env-unknown.out" "$ROOT/env-unknown.err" \
    env DRAFTING_REPO=acme/env-selected STUB_VISIBILITY=unknown "$helper" ensure
  assert_exit "credential-origin: env-selected unknown visibility" 3
  assert_registration "credential-origin: env-selected unknown stays unregistered" \
    env-selected-id unregistered

  run_capture "$ROOT/env-private.out" "$ROOT/env-private.err" \
    env DRAFTING_REPO=acme/env-selected STUB_VISIBILITY=private "$helper" ensure
  assert_exit "credential-origin: env-selected private visibility" 0
  if [ -d "$env_root/docs" ] && [ -d "$env_root/ledger" ]; then
    pass "credential-origin: env-selected private materializes the layout"
  else
    bad "credential-origin: env-selected private materializes the layout"
  fi
  assert_registration "credential-origin: env-selected private registers" \
    env-selected-id registered
}

case_store_failures() {
  new_isolated_root
  if ! make_remote_project; then
    bad "store-failures: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"

  # A non-empty non-OpenSpec folder is refused with the folder and reason.
  local junk="$ROOT/nonempty-folder"
  mkdir -p "$junk"
  printf 'keep me\n' >"$junk/keep.txt"
  run_capture "$ROOT/junk.out" "$ROOT/junk.err" \
    "$helper" init --local "$junk" --init-store
  assert_exit "store-failures: non-empty non-OpenSpec folder" 1
  assert_mentions "store-failures: non-empty non-OpenSpec folder" "$RUN_STDERR" "$junk"
  assert_mentions "store-failures: non-empty non-OpenSpec folder" "$RUN_STDERR" "no OpenSpec root"
  if [ ! -e "$cfg" ] && [ ! -e "$junk/openspec" ] &&
    [ "$(cat "$junk/keep.txt")" = "keep me" ]; then
    pass "store-failures: non-empty folder keeps its data and writes nothing"
  else
    bad "store-failures: non-empty folder keeps its data and writes nothing"
  fi

  # A missing store root is refused for init and is not initialized implicitly.
  make_remote_plain_fixture acme/missing-store
  rm -f -- "$cfg"
  run_capture "$ROOT/missing.out" "$ROOT/missing.err" \
    env STUB_VISIBILITY=private "$helper" init --repo acme/missing-store
  assert_exit "store-failures: missing store root" 1
  assert_mentions "store-failures: missing store root" "$RUN_STDERR" "no OpenSpec root"
  if [ ! -e "$cfg" ] && [ ! -e "$REPO_ROOT/acme/missing-store/openspec" ]; then
    pass "store-failures: missing store root writes no config or root"
  else
    bad "store-failures: missing store root writes no config or root"
  fi

  # An unhealthy doctor exits 1 and includes the doctor summary.
  make_remote_metadata_fixture acme/unhealthy-store unhealthy-store-id
  local unhealthy_root
  unhealthy_root="$(clone_remote_fixture acme/unhealthy-store)"
  openspec store register "$unhealthy_root" --id unhealthy-store-id --yes --json \
    >/dev/null 2>&1
  rm -f -- "$unhealthy_root/openspec/config.yaml"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/unhealthy-store",
  "path": "$unhealthy_root",
  "store": "unhealthy-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/unhealthy.out" "$ROOT/unhealthy.err" "$helper" ensure
  assert_exit "store-failures: unhealthy doctor" 1
  assert_mentions "store-failures: unhealthy doctor" "$RUN_STDERR" "not healthy"
  assert_mentions "store-failures: unhealthy doctor" "$RUN_STDERR" "healthy=false"
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$unhealthy_root/docs" ]; then
    pass "store-failures: unhealthy doctor writes no config or layout"
  else
    bad "store-failures: unhealthy doctor writes no config or layout"
  fi

  # A duplicate ID at another live path exits 1 and names both paths.
  local holder="$ROOT/duplicate-holder"
  openspec store setup duplicate-store-id --path "$holder" --no-init-git --json \
    >/dev/null
  make_remote_metadata_fixture acme/duplicate-store duplicate-store-id
  local duplicate_root
  duplicate_root="$(clone_remote_fixture acme/duplicate-store)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/duplicate-store",
  "path": "$duplicate_root",
  "store": "duplicate-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/duplicate.out" "$ROOT/duplicate.err" "$helper" ensure
  assert_exit "store-failures: duplicate ID" 1
  if printf '%s\n' "$RUN_STDERR" | grep -qF -- "$holder" &&
    printf '%s\n' "$RUN_STDERR" | grep -qF -- "$duplicate_root"; then
    pass "store-failures: duplicate ID names both paths"
  else
    bad "store-failures: duplicate ID names both paths (got '$RUN_STDERR')"
  fi
  if [ ! -e "$duplicate_root/docs" ]; then
    pass "store-failures: duplicate ID creates no layout"
  else
    bad "store-failures: duplicate ID creates no layout"
  fi

  # Metadata version other than 1 exits 1 and writes nothing.
  make_remote_metadata_fixture acme/version-store version-store-id 2
  local version_root
  version_root="$(clone_remote_fixture acme/version-store)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/version-store",
  "path": "$version_root",
  "store": "version-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/version.out" "$ROOT/version.err" "$helper" ensure
  assert_exit "store-failures: metadata version mismatch" 1
  assert_mentions "store-failures: metadata version mismatch" "$RUN_STDERR" "not supported"
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$version_root/docs" ]; then
    pass "store-failures: version mismatch writes no config or layout"
  else
    bad "store-failures: version mismatch writes no config or layout"
  fi

  # An unregistered clone reports unregistered from status and ensure registers.
  make_remote_metadata_fixture acme/unregistered-store unregistered-store-id
  local unregistered_root
  unregistered_root="$(clone_remote_fixture acme/unregistered-store)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/unregistered-store",
  "path": "$unregistered_root",
  "store": "unregistered-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/unregistered.out" "$ROOT/unregistered.err" "$helper" status
  assert_exit "store-failures: unregistered status" 0
  if printf '%s\n' "$RUN_STDOUT" | grep -qx 'registration: unregistered'; then
    pass "store-failures: status reports unregistered"
  else
    bad "store-failures: status reports unregistered (got '$RUN_STDOUT')"
  fi
  assert_registration "store-failures: unregistered before ensure" \
    unregistered-store-id unregistered
  run_capture "$ROOT/unregistered-ensure.out" "$ROOT/unregistered-ensure.err" \
    "$helper" ensure
  assert_exit "store-failures: ensure registers an unregistered clone" 0
  assert_registration "store-failures: unregistered after ensure" \
    unregistered-store-id registered

  # A stale registry entry reports stale from status and ensure repairs it.
  local stale_old="$ROOT/stale-old-entry"
  openspec store setup stale-store-id --path "$stale_old" --no-init-git --json \
    >/dev/null
  rm -rf -- "$stale_old"
  make_remote_metadata_fixture acme/stale-store stale-store-id
  local stale_root
  stale_root="$(clone_remote_fixture acme/stale-store)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-store",
  "path": "$stale_root",
  "store": "stale-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  run_capture "$ROOT/stale.out" "$ROOT/stale.err" "$helper" status
  assert_exit "store-failures: stale status" 0
  if printf '%s\n' "$RUN_STDOUT" | grep -qx 'registration: stale'; then
    pass "store-failures: status reports stale"
  else
    bad "store-failures: status reports stale (got '$RUN_STDOUT')"
  fi
  assert_mentions "store-failures: stale status warns" "$RUN_STDERR" "missing path"
  assert_registration "store-failures: stale before ensure" stale-store-id stale
  run_capture "$ROOT/stale-ensure.out" "$ROOT/stale-ensure.err" "$helper" ensure
  assert_exit "store-failures: ensure repairs a stale entry" 0
  assert_registration "store-failures: stale after ensure" stale-store-id registered

  # A remote store with no Git remote fails init/ensure and warns in status.
  make_remote_store_fixture acme/no-remote-store no-remote-store-id
  local no_remote_root
  no_remote_root="$(clone_remote_fixture acme/no-remote-store)"
  git -C "$no_remote_root" remote remove origin
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/no-remote-store",
  "path": "$no_remote_root",
  "store": "no-remote-store-id",
  "visibility": "private",
  "verified_at": "2026-12-01T00:00:00Z"
}
JSON
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/no-remote-status.out" "$ROOT/no-remote-status.err" \
    "$helper" status
  assert_exit "store-failures: no remote status" 0
  assert_mentions "store-failures: no remote status warns" "$RUN_STDERR" "origin"
  run_capture "$ROOT/no-remote-ensure.out" "$ROOT/no-remote-ensure.err" \
    "$helper" ensure
  assert_exit "store-failures: no remote ensure" 1
  assert_mentions "store-failures: no remote ensure" "$RUN_STDERR" "no origin remote"
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$no_remote_root/docs" ]; then
    pass "store-failures: no remote ensure writes no config or layout"
  else
    bad "store-failures: no remote ensure writes no config or layout"
  fi
  run_capture "$ROOT/no-remote-check.out" "$ROOT/no-remote-check.err" "$helper" check
  assert_exit "store-failures: no remote check fails closed" 1

  # A clone whose origin is missing init is refused and writes no config.
  make_remote_store_fixture acme/init-no-origin init-no-origin-id
  rm -f -- "$cfg"
  run_capture "$ROOT/init-no-origin.out" "$ROOT/init-no-origin.err" \
    env STUB_VISIBILITY=private STUB_MISSING_ORIGIN=1 \
    "$helper" init --repo acme/init-no-origin
  assert_exit "store-failures: init with no origin" 1
  assert_mentions "store-failures: init with no origin" "$RUN_STDERR" "no origin remote"
  if [ ! -e "$cfg" ]; then
    pass "store-failures: init with no origin writes no config"
  else
    bad "store-failures: init with no origin writes no config"
  fi

  # None of these failures fall through to the fallback root.
  if [ ! -e "$PROJECT/.drafting" ]; then
    pass "store-failures: no failure falls through to the fallback"
  else
    bad "store-failures: no failure falls through to the fallback"
  fi
}

# ---------------------------------------------------------------------------
# Group 10: staleness, locking, and detached clones
# ---------------------------------------------------------------------------

# A verification stamp older than seven days warns from path and status, check
# reports WARN verified-stale, and check --verify forces a fresh visibility and
# store-doctor read without writing.
case_stale_stamp() {
  new_isolated_root
  if ! make_remote_project; then
    bad "stale-stamp: drafting helper exists"
    return 0
  fi
  local helper="$PROJECT/.devcontainer/bin/drafting"
  local cfg="$PROJECT/.devcontainer/drafting.json"
  export REPO_ROOT="$ROOT/repos"

  if ! make_remote_store_fixture acme/stale-repo stale-id; then
    bad "stale-stamp: remote store fixture is created"
    return 0
  fi
  local root
  root="$(clone_remote_fixture acme/stale-repo)"
  if ! openspec store register "$root" --yes --json >/dev/null 2>&1; then
    bad "stale-stamp: clone store registers"
    return 0
  fi
  mkdir -p "$root/docs" "$root/issues" "$root/ledger"

  local old_stamp
  old_stamp="$(days_ago_stamp 8)"
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-repo",
  "path": "$root",
  "store": "stale-id",
  "visibility": "private",
  "verified_at": "$old_stamp"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"

  # path prints the root and warns about the stale stamp, still exiting 0.
  run_capture "$ROOT/stale-path.out" "$ROOT/stale-path.err" "$helper" path
  assert_exit "stale-stamp: path" 0
  if [ "$RUN_STDOUT" = "$(realpath -m -- "$root")" ]; then
    pass "stale-stamp: path still prints the root"
  else
    bad "stale-stamp: path still prints the root (got '$RUN_STDOUT')"
  fi
  assert_mentions "stale-stamp: path warning" "$RUN_STDERR" "seven days"
  assert_mentions "stale-stamp: path warning names verified_at" "$RUN_STDERR" \
    "verified_at"

  # path --store prints the store ID and still warns about the stale stamp.
  run_capture "$ROOT/stale-path-store.out" "$ROOT/stale-path-store.err" \
    "$helper" path --store
  assert_exit "stale-stamp: path --store" 0
  if [ "$RUN_STDOUT" = "stale-id" ]; then
    pass "stale-stamp: path --store still prints the store ID"
  else
    bad "stale-stamp: path --store still prints the store ID (got '$RUN_STDOUT')"
  fi
  assert_mentions "stale-stamp: path --store warning" "$RUN_STDERR" \
    "seven days"

  # status reports a warning and exits 0; JSON carries the same warning.
  run_capture "$ROOT/stale-status.out" "$ROOT/stale-status.err" "$helper" status
  assert_exit "stale-stamp: status" 0
  assert_mentions "stale-stamp: status warning" "$RUN_STDERR" "seven days"
  run_capture "$ROOT/stale-status-json.out" "$ROOT/stale-status-json.err" \
    "$helper" status --json
  assert_exit "stale-stamp: status --json" 0
  if python3 - "$ROOT/stale-status-json.out" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as handle:
    data = json.load(handle)
raise SystemExit(0 if any("seven days" in item for item in data["warnings"]) else 1)
PY
  then
    pass "stale-stamp: status JSON warns about the stale stamp"
  else
    bad "stale-stamp: status JSON warns about the stale stamp"
  fi

  # check reports WARN verified-stale and exits 0; --strict turns it into 1.
  run_capture "$ROOT/stale-check.out" "$ROOT/stale-check.err" "$helper" check
  assert_exit "stale-stamp: check" 0
  assert_mentions "stale-stamp: check warns" "$RUN_STDOUT" "WARN verified-stale"
  run_capture "$ROOT/stale-check-strict.out" "$ROOT/stale-check-strict.err" \
    "$helper" check --strict
  assert_exit "stale-stamp: check --strict" 1
  assert_mentions "stale-stamp: --strict still warns" "$RUN_STDOUT" \
    "WARN verified-stale"

  # check --verify probes the sibling repo helper and forces a fresh doctor
  # read. Both are observed through logging wrappers.
  local real_openspec wrapper
  real_openspec="$(command -v openspec)"
  wrapper="$ROOT/wrapperbin"
  mkdir -p "$wrapper"
  cat >"$wrapper/openspec" <<'EOF'
#!/usr/bin/env bash
printf 'openspec %s\n' "$*" >>"${PROBE_LOG:?}"
exec "${REAL_OPENSPEC:?}" "$@"
EOF
  chmod 700 "$wrapper/openspec"
  : >"$STUB_REPO_LOG"
  : >"$ROOT/probe.log"
  run_capture "$ROOT/stale-verify.out" "$ROOT/stale-verify.err" \
    env PATH="$wrapper:$PATH" PROBE_LOG="$ROOT/probe.log" \
    REAL_OPENSPEC="$real_openspec" STUB_VISIBILITY=private \
    "$helper" check --verify
  assert_exit "stale-stamp: check --verify private" 0
  if grep -qF -- "visibility acme/stale-repo" "$STUB_REPO_LOG"; then
    pass "stale-stamp: --verify probes fresh visibility"
  else
    bad "stale-stamp: --verify probes fresh visibility"
  fi
  if grep -qF -- "store doctor stale-id --json" "$ROOT/probe.log"; then
    pass "stale-stamp: --verify probes a fresh store doctor"
  else
    bad "stale-stamp: --verify probes a fresh store doctor"
  fi
  assert_mentions "stale-stamp: --verify reports the fresh visibility" \
    "$RUN_STDOUT" "OK verify-visibility"

  # A fresh public or unknown result is a privacy refusal (exit 3), and an
  # unhealthy doctor is an operational failure (exit 1). Neither writes.
  run_capture "$ROOT/stale-public.out" "$ROOT/stale-public.err" \
    env STUB_VISIBILITY=public "$helper" check --verify
  assert_exit "stale-stamp: --verify public" 3
  assert_mentions "stale-stamp: --verify public fails privacy" "$RUN_STDOUT" \
    "FAIL privacy"
  run_capture "$ROOT/stale-unknown.out" "$ROOT/stale-unknown.err" \
    env STUB_VISIBILITY=unknown "$helper" check --verify
  assert_exit "stale-stamp: --verify unknown" 3
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ]; then
    pass "stale-stamp: path, status, check, and verify do not write"
  else
    bad "stale-stamp: path, status, check, and verify do not write"
  fi

  # An invalid stamp warns instead of crashing.
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/stale-repo",
  "path": "$root",
  "store": "stale-id",
  "visibility": "private",
  "verified_at": "not-a-timestamp"
}
JSON
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"
  run_capture "$ROOT/stale-invalid-path.out" "$ROOT/stale-invalid-path.err" \
    "$helper" path
  assert_exit "stale-stamp: invalid stamp path" 0
  assert_mentions "stale-stamp: invalid stamp path warns" "$RUN_STDERR" \
    "verified_at"
  run_capture "$ROOT/stale-invalid-status.out" "$ROOT/stale-invalid-status.err" \
    "$helper" status
  assert_exit "stale-stamp: invalid stamp status" 0
  assert_mentions "stale-stamp: invalid stamp status warns" "$RUN_STDERR" \
    "verified_at"
  run_capture "$ROOT/stale-invalid-check.out" "$ROOT/stale-invalid-check.err" \
    "$helper" check
  assert_exit "stale-stamp: invalid stamp check" 0
  assert_mentions "stale-stamp: invalid stamp check warns" "$RUN_STDOUT" \
    "WARN verified-stale"

  # An unhealthy doctor makes check --verify exit 1.
  rm -f -- "$root/openspec/config.yaml"
  run_capture "$ROOT/stale-unhealthy.out" "$ROOT/stale-unhealthy.err" \
    env STUB_VISIBILITY=private "$helper" check --verify
  assert_exit "stale-stamp: --verify unhealthy doctor" 1
  assert_mentions "stale-stamp: --verify unhealthy doctor" "$RUN_STDOUT" \
    "FAIL store-doctor"

  # No path, status, check, or verify run writes the config.
  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "stale-stamp: read-only commands write nothing"
  else
    bad "stale-stamp: read-only commands write nothing"
  fi
}

# Two concurrent use-local writers serialize on the lock, leave exactly one
# valid mode-600 config, no temp residue, and a single store registration.
case_parallel_init() {
  new_isolated_root
  local project="$ROOT/parallel-project"
  if ! make_git_project "$project" 1; then
    bad "parallel-init: drafting helper exists"
    return 0
  fi
  local helper="$project/.devcontainer/bin/drafting"
  local cfg="$project/.devcontainer/drafting.json"
  local lock="$project/.devcontainer/.drafting.lock"
  local fallback="$project/.drafting"
  local status1 status2 pid1 pid2

  set +e
  "$helper" use-local >"$ROOT/writer1.out" 2>"$ROOT/writer1.err" &
  pid1=$!
  "$helper" use-local >"$ROOT/writer2.out" 2>"$ROOT/writer2.err" &
  pid2=$!
  wait "$pid1"
  status1=$?
  wait "$pid2"
  status2=$?
  set -e

  if [ "$status1" -eq 0 ] && [ "$status2" -eq 0 ]; then
    pass "parallel-init: both use-local writers exit 0"
  else
    bad "parallel-init: both use-local writers exit 0 (got $status1 and $status2)"
    printf '%s\n' "writer1: $(cat "$ROOT/writer1.err")" >&2
    printf '%s\n' "writer2: $(cat "$ROOT/writer2.err")" >&2
  fi

  local id
  id="$(expected_fallback_id "$project")"
  assert_config_value "parallel-init: config path" "$cfg" "path" \
    "$(realpath -m -- "$fallback")"
  assert_config_value "parallel-init: config store" "$cfg" "store" "$id"
  assert_config_value "parallel-init: config visibility" "$cfg" "visibility" \
    "local-only"
  assert_mode "parallel-init: config" "$cfg" 600
  assert_mode "parallel-init: fallback root" "$fallback" 700

  if [ -f "$fallback/openspec/config.yaml" ] &&
    [ -n "$(find "$fallback" -mindepth 1 -print -quit)" ]; then
    pass "parallel-init: fallback store is materialized once"
  else
    bad "parallel-init: fallback store is materialized once"
  fi

  local configs
  configs="$(find "$project/.devcontainer" -maxdepth 1 -name 'drafting.json' \
    -print | wc -l)"
  if [ "$configs" -eq 1 ]; then
    pass "parallel-init: exactly one config remains"
  else
    bad "parallel-init: exactly one config remains (got $configs)"
  fi

  local residue
  residue="$(find "$project/.devcontainer" -maxdepth 1 \
    \( -name '.drafting.json.*' -o -name '*.tmp' \) -print)"
  if [ -z "$residue" ]; then
    pass "parallel-init: no temp file residue remains"
  else
    bad "parallel-init: no temp file residue remains (got '$residue')"
  fi

  if [ -f "$lock" ] && [ ! -s "$lock" ]; then
    pass "parallel-init: lock file is empty and holds no secret"
  else
    bad "parallel-init: lock file is empty and holds no secret"
  fi
  assert_mode "parallel-init: lock file" "$lock" 600

  local registrations
  registrations="$(openspec store list --json 2>/dev/null | python3 -c '
import json
import sys

identifier = sys.argv[1]
data = json.load(sys.stdin)
print(sum(1 for store in data.get("stores", []) if store.get("id") == identifier))
' "$id")"
  if [ "$registrations" = "1" ]; then
    pass "parallel-init: store is registered exactly once"
  else
    bad "parallel-init: store is registered exactly once (got $registrations)"
  fi

  # Static writer contract: one lock, a same-directory temp file, an atomic
  # same-directory rename, and no shell tracing.
  local pattern
  for pattern in 'flock -x 9' 'mktemp "$dir/.drafting.json.XXXXXX"' \
    'mv -f -T' 'chmod 600'; do
    if grep -qF -- "$pattern" "$helper"; then
      pass "parallel-init: helper contains '$pattern'"
    else
      bad "parallel-init: helper contains '$pattern'"
    fi
  done
  local body
  for body in _init_remote_body _init_local_body _use_local_body \
    _ensure_remote_body _ensure_local_body _ensure_fallback_body; do
    if grep -qF -- "with_writer_lock $body" "$helper"; then
      pass "parallel-init: $body runs under the writer lock"
    else
      bad "parallel-init: $body runs under the writer lock"
    fi
  done
  if ! grep -qF -- 'eval ' "$helper" && ! grep -qF -- 'set -x' "$helper"; then
    pass "parallel-init: helper uses no eval or shell tracing"
  else
    bad "parallel-init: helper uses no eval or shell tracing"
  fi
}

# A detached drafting clone warns from status and check and fails only under
# check --strict. A missing Git HEAD is a warning, never a crash.
case_detached() {
  new_isolated_root
  make_config_fixture
  local helper="$HELPER"
  if [ ! -f "$helper" ]; then
    bad "detached: drafting helper exists"
    return 0
  fi
  export REPO_ROOT="$ROOT/repos"
  unset DRAFTING_REPO DRAFTING_CONFIG
  local cfg="$PROJECT/.devcontainer/drafting.json"
  local root="$ROOT/detached-clone"

  git init -q "$root"
  git -C "$root" config user.email fixture@example.invalid
  git -C "$root" config user.name fixture
  if ! openspec store setup detached-id --path "$root" --no-init-git --json \
    >/dev/null; then
    bad "detached: store fixture is created"
    return 0
  fi
  git -C "$root" add -A
  git -C "$root" commit -qm fixture >/dev/null
  git -C "$root" checkout -q --detach
  mkdir -p "$root/docs" "$root/issues" "$root/ledger"
  if ! openspec store register "$root" --id detached-id --yes --json \
    >/dev/null 2>&1; then
    bad "detached: store registers"
    return 0
  fi
  write_config "$cfg" <<JSON
{
  "version": 1,
  "mode": "remote",
  "repo": "acme/detached-repo",
  "path": "$root",
  "store": "detached-id",
  "visibility": "private",
  "verified_at": "$(days_ago_stamp 1)"
}
JSON
  local cfg_before
  cfg_before="$(sha256sum "$cfg" | awk '{print $1}')"

  run_capture "$ROOT/detached-status.out" "$ROOT/detached-status.err" \
    "$helper" status
  assert_exit "detached: status" 0
  assert_mentions "detached: status warns" "$RUN_STDERR" "detached HEAD"
  run_capture "$ROOT/detached-status-json.out" "$ROOT/detached-status-json.err" \
    "$helper" status --json
  assert_exit "detached: status --json" 0
  assert_json_field "detached: status JSON" "$ROOT/detached-status-json.out" \
    "detached" "true"

  run_capture "$ROOT/detached-check.out" "$ROOT/detached-check.err" \
    "$helper" check
  assert_exit "detached: check" 0
  assert_mentions "detached: check warns" "$RUN_STDOUT" "WARN detached"
  run_capture "$ROOT/detached-strict.out" "$ROOT/detached-strict.err" \
    "$helper" check --strict
  assert_exit "detached: check --strict" 1
  assert_mentions "detached: --strict still warns" "$RUN_STDOUT" "WARN detached"

  # A missing HEAD is a broken repository: warn from status and check, no crash.
  rm -f -- "$root/.git/HEAD"
  run_capture "$ROOT/broken-status.out" "$ROOT/broken-status.err" \
    "$helper" status
  assert_exit "detached: broken repo status" 0
  assert_mentions "detached: broken repo status warns" "$RUN_STDERR" "Git HEAD"
  run_capture "$ROOT/broken-check.out" "$ROOT/broken-check.err" \
    "$helper" check
  assert_exit "detached: broken repo check" 0
  assert_mentions "detached: broken repo check warns" "$RUN_STDOUT" "WARN detached"

  if [ "$cfg_before" = "$(sha256sum "$cfg" | awk '{print $1}')" ] &&
    [ ! -e "$PROJECT/.devcontainer/.drafting.lock" ]; then
    pass "detached: status and check write nothing"
  else
    bad "detached: status and check write nothing"
  fi
}

# Scan the tracked files under a repository root for a private drafting name and
# high-confidence secret shapes. Only a category and a tracked path are printed,
# never the matching line or value, so the scan can run in CI without echoing
# what it found. The private name comes only from DRAFTING_REAL_NAME or from an
# untracked, mode-600 DRAFTING_REAL_NAME_FILE; any other source is refused
# closed with exit 2.
static_privacy_scan() {
  local root="${1:-$REPO}"
  local real="" name_file="${DRAFTING_REAL_NAME_FILE:-}" mode rel path
  local check_file i findings=0
  local synthetic="drafting-$(printf 'synthetic')-sentinel"
  local -a categories=(
    github-token
    github-pat
    gitlab-token
    cloud-key
    private-key
    credential-url
    authorization
    bearer
  )
  local -a patterns=(
    'gh[pousr]_[A-Za-z0-9]{20,}'
    'github_pat_[A-Za-z0-9_]{20,}'
    'glpat-[A-Za-z0-9_-]{20,}'
    'AKIA[0-9A-Z]{16}'
    '-----BEGIN( [A-Z0-9]+)* PRIVATE KEY-----'
    '[A-Za-z][A-Za-z0-9+.-]*://[^/@[:space:]]+:[^/@[:space:]]+@'
    '[Aa]uthorization[[:space:]]*:[[:space:]]*[^[:space:]]'
    '[Bb]earer[[:space:]]+[A-Za-z0-9._~+/=-]{16,}'
  )

  if ! git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
    printf 'static-privacy: root is not a Git repository\n' >&2
    return 2
  fi

  if [ -n "${DRAFTING_REAL_NAME:-}" ] && [ -n "$name_file" ]; then
    printf 'static-privacy: set only one of DRAFTING_REAL_NAME and DRAFTING_REAL_NAME_FILE\n' >&2
    return 2
  fi

  if [ -n "${DRAFTING_REAL_NAME:-}" ]; then
    real="$DRAFTING_REAL_NAME"
  elif [ -n "$name_file" ]; then
    if [ -L "$name_file" ] || [ ! -f "$name_file" ]; then
      printf 'static-privacy: DRAFTING_REAL_NAME_FILE must be an untracked regular mode-600 file\n' >&2
      return 2
    fi
    name_file="$(realpath -- "$name_file")"
    mode="$(stat -c '%a' "$name_file" 2>/dev/null || true)"
    if [ "$mode" != "600" ]; then
      printf 'static-privacy: DRAFTING_REAL_NAME_FILE must be an untracked regular mode-600 file\n' >&2
      return 2
    fi
    if git -C "$root" ls-files --error-unmatch -- "$name_file" >/dev/null 2>&1; then
      printf 'static-privacy: DRAFTING_REAL_NAME_FILE must be an untracked regular mode-600 file\n' >&2
      return 2
    fi
    IFS= read -r real <"$name_file" || true
    real="${real%$'\r'}"
  fi

  if [ -z "$real" ]; then
    printf 'SKIP real-name check (DRAFTING_REAL_NAME and DRAFTING_REAL_NAME_FILE not set)\n'
  fi

  # A tracked `.beads/` path or a `.beads` directory in the base worktree is a
  # ledger leak. Exclude Git metadata and the ignored workspace clone root so a
  # separate clone's ledger does not count as base data.
  while IFS= read -r -d '' rel; do
    case "$rel" in
      .beads/* | */.beads/*)
        printf 'PRIVACY tracked-beads: %s\n' "$rel" >&2
        findings=1
        ;;
    esac
  done < <(git -C "$root" ls-files -z)

  while IFS= read -r -d '' path; do
    rel="${path#"$root"/}"
    printf 'PRIVACY beads-directory: %s\n' "$rel" >&2
    findings=1
  done < <(find "$root" \( -name .git -o -path "$root/repos" \) -prune -o \
    -type d -name .beads -print0 2>/dev/null)

  while IFS= read -r -d '' rel; do
    path="$root/$rel"
    [ -f "$path" ] || continue
    [ -L "$path" ] && continue
    [ -r "$path" ] || continue
    for i in "${!patterns[@]}"; do
      if grep -Eq -- "${patterns[$i]}" "$path" 2>/dev/null; then
        printf 'PRIVACY %s: %s\n' "${categories[$i]}" "$rel" >&2
        findings=1
      fi
    done
    if [ "$rel" != "test/drafting-smoke.sh" ] &&
      grep -qF -- "$synthetic" "$path" 2>/dev/null; then
      printf 'PRIVACY private-name: %s\n' "$rel" >&2
      findings=1
    fi
    if [ -n "$real" ] && [ "$real" != "$synthetic" ] &&
      [ "$rel" != "test/drafting-smoke.sh" ] &&
      grep -qF -- "$real" "$path" 2>/dev/null; then
      printf 'PRIVACY private-name: %s\n' "$rel" >&2
      findings=1
    fi
  done < <(git -C "$root" ls-files -z)

  # Dedicated self-check: the tracked test source itself must never carry the
  # synthetic sentinel or the supplied private name.
  check_file="$root/test/drafting-smoke.sh"
  if [ -f "$check_file" ] &&
    grep -qF -- "$synthetic" "$check_file" 2>/dev/null; then
    printf 'PRIVACY private-name-selfcheck: test/drafting-smoke.sh\n' >&2
    findings=1
  fi
  if [ -n "$real" ] && [ "$real" != "$synthetic" ] && [ -f "$check_file" ] &&
    grep -qF -- "$real" "$check_file" 2>/dev/null; then
    printf 'PRIVACY private-name-selfcheck: test/drafting-smoke.sh\n' >&2
    findings=1
  fi

  if [ "$findings" -ne 0 ]; then
    printf 'PRIVACY SCAN FAILED\n' >&2
    return 1
  fi
  printf 'PRIVACY SCAN PASSED\n'
  return 0
}

# Static privacy: scan tracked files for a private drafting name and
# high-confidence secret shapes. The real name is accepted only out of band,
# and diagnostics name a category and path, never the matching value.
case_static_privacy() {
  new_isolated_root
  local synthetic ghp pat glpat cloud begin header auth_word url
  local fixture leak real_file real_value category value index
  local saved_real_name="${DRAFTING_REAL_NAME:-}"
  local saved_real_name_file="${DRAFTING_REAL_NAME_FILE:-}"
  local operator_name=""

  synthetic="drafting-$(printf 'synthetic')-sentinel"
  ghp="ghp_$(printf 'a%.0s' $(seq 1 24))"
  pat="github_pat_$(printf 'b%.0s' $(seq 1 24))"
  glpat="glpat-$(printf 'c%.0s' $(seq 1 22))"
  cloud="AKIA$(printf 'D%.0s' $(seq 1 16))"
  begin="$(printf -- '-----BEGIN')"
  header="$begin RSA PRIVATE KEY-----"
  auth_word="Authorization"
  url="$(credential_url user "$(printf 'q%.0s' $(seq 1 12))" example.invalid repo.git)"

  # With no out-of-band name the real worktree passes and the skip is visible.
  # The demonstration runs in a subshell so it cannot consume the operator's
  # out-of-band name that the documented invocation supplies.
  if (
    unset DRAFTING_REAL_NAME DRAFTING_REAL_NAME_FILE
    static_privacy_scan "$REPO"
  ) >"$ROOT/worktree.out" 2>"$ROOT/worktree.err"; then
    RUN_STATUS=0
  else
    RUN_STATUS=$?
  fi
  RUN_STDOUT="$(cat "$ROOT/worktree.out")"
  RUN_STDERR="$(cat "$ROOT/worktree.err")"
  assert_exit "static-privacy: real worktree without a real name" 0
  assert_mentions "static-privacy: real worktree without a real name" \
    "$RUN_STDOUT" "SKIP real-name check"

  # The no-name demonstration must not consume an operator-supplied name; the
  # documented invocation relies on it for the final real-worktree scan.
  if [ "${DRAFTING_REAL_NAME:-}" = "$saved_real_name" ] &&
    [ "${DRAFTING_REAL_NAME_FILE:-}" = "$saved_real_name_file" ]; then
    pass "static-privacy: no-name demonstration preserves the operator environment"
  else
    bad "static-privacy: no-name demonstration preserves the operator environment"
  fi

  # A disposable tracked fixture carries the synthetic name, the self-check
  # target, and one value per shape category.
  fixture="$ROOT/privacy-fixture"
  mkdir -p "$fixture/test"
  {
    printf 'private name: %s\n' "$synthetic"
    printf 'github token: %s\n' "$ghp"
    printf 'github pat: %s\n' "$pat"
    printf 'gitlab token: %s\n' "$glpat"
    printf 'cloud key: %s\n' "$cloud"
    printf 'key header: %s\n' "$header"
    printf 'credential url: %s\n' "$url"
    printf '%s: Bearer %s\n' "$auth_word" "$ghp"
    printf 'raw authorization value: %s\n' "$ghp"
  } >"$fixture/leak.txt"
  printf 'self-check sentinel: %s\n' "$synthetic" \
    >"$fixture/test/drafting-smoke.sh"
  git init -q "$fixture"
  git -C "$fixture" add leak.txt test/drafting-smoke.sh

  # The fixture fails the scan and reports every category and path without the
  # value or the matching line.
  run_capture "$ROOT/fixture.out" "$ROOT/fixture.err" \
    static_privacy_scan "$fixture"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "static-privacy: tracked fixture fails the scan"
  else
    bad "static-privacy: tracked fixture fails the scan"
  fi
  for category in private-name github-token github-pat gitlab-token \
    cloud-key private-key credential-url authorization bearer; do
    assert_mentions "static-privacy: fixture category $category" \
      "$RUN_STDERR" "PRIVACY $category"
  done
  assert_mentions "static-privacy: fixture self-check" "$RUN_STDERR" \
    "private-name-selfcheck: test/drafting-smoke.sh"

  index=0
  for value in "$synthetic" "$ghp" "$pat" "$glpat" "$cloud" "$header" "$url"; do
    index=$((index + 1))
    if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$value"; then
      bad "static-privacy: fixture output hides value $index"
    else
      pass "static-privacy: fixture output hides value $index"
    fi
  done
  for value in 'private name:' 'github token:' 'key header:' 'credential url:' \
    "$auth_word:"; do
    if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$value"; then
      bad "static-privacy: fixture output hides matching line content"
    else
      pass "static-privacy: fixture output hides matching line content"
    fi
  done

  # An untracked mode-600 out-of-band file lets the clean worktree pass. The
  # file-source subcases run with only the file set, so drop an ambient direct
  # name here; the operator value is restored for the final real-worktree scan.
  unset DRAFTING_REAL_NAME
  real_value="drafting-$(printf 'outofband')-name"
  real_file="$ROOT/real-name.txt"
  printf '%s\n' "$real_value" >"$real_file"
  chmod 600 "$real_file"
  export DRAFTING_REAL_NAME_FILE="$real_file"
  run_capture "$ROOT/real-clean.out" "$ROOT/real-clean.err" \
    static_privacy_scan "$REPO"
  assert_exit "static-privacy: mode-600 out-of-band file on the real worktree" 0
  if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF 'SKIP real-name check'; then
    bad "static-privacy: a supplied real name is not skipped"
  else
    pass "static-privacy: a supplied real name is not skipped"
  fi

  # The same out-of-band value in a tracked fixture fails, and the name stays
  # out of the diagnostics.
  leak="$ROOT/tracked-leak"
  mkdir -p "$leak"
  printf 'configured name: %s\n' "$real_value" >"$leak/config.txt"
  git init -q "$leak"
  git -C "$leak" add config.txt
  run_capture "$ROOT/tracked-leak.out" "$ROOT/tracked-leak.err" \
    static_privacy_scan "$leak"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "static-privacy: tracked fixture with the real name fails"
  else
    bad "static-privacy: tracked fixture with the real name fails"
  fi
  assert_mentions "static-privacy: tracked fixture with the real name" \
    "$RUN_STDERR" "PRIVACY private-name: config.txt"
  if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$real_value"; then
    bad "static-privacy: real name stays out of the diagnostics"
  else
    pass "static-privacy: real name stays out of the diagnostics"
  fi
  unset DRAFTING_REAL_NAME_FILE

  # The direct environment variable is accepted and detected too.
  export DRAFTING_REAL_NAME="$synthetic"
  run_capture "$ROOT/env-name.out" "$ROOT/env-name.err" \
    static_privacy_scan "$fixture"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "static-privacy: environment real name fails a tracked leak"
  else
    bad "static-privacy: environment real name fails a tracked leak"
  fi
  unset DRAFTING_REAL_NAME

  # A tracked name file is refused closed with exit 2 and no value in output.
  chmod 600 "$leak/config.txt"
  export DRAFTING_REAL_NAME_FILE="$leak/config.txt"
  run_capture "$ROOT/tracked-name-file.out" "$ROOT/tracked-name-file.err" \
    static_privacy_scan "$leak"
  assert_exit "static-privacy: tracked name file is refused" 2
  if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$real_value"; then
    bad "static-privacy: tracked name file hides its value"
  else
    pass "static-privacy: tracked name file hides its value"
  fi

  # A wrong-mode untracked name file is refused closed with exit 2.
  chmod 644 "$real_file"
  export DRAFTING_REAL_NAME_FILE="$real_file"
  run_capture "$ROOT/mode-name-file.out" "$ROOT/mode-name-file.err" \
    static_privacy_scan "$REPO"
  assert_exit "static-privacy: wrong-mode name file is refused" 2
  if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$real_value"; then
    bad "static-privacy: wrong-mode name file hides its value"
  else
    pass "static-privacy: wrong-mode name file hides its value"
  fi
  chmod 600 "$real_file"
  unset DRAFTING_REAL_NAME_FILE

  # Setting both sources is a usage error (exit 2), not a silent preference.
  export DRAFTING_REAL_NAME="$synthetic"
  export DRAFTING_REAL_NAME_FILE="$real_file"
  run_capture "$ROOT/two-name-sources.out" "$ROOT/two-name-sources.err" \
    static_privacy_scan "$REPO"
  assert_exit "static-privacy: two real-name sources are refused" 2
  unset DRAFTING_REAL_NAME DRAFTING_REAL_NAME_FILE

  # A tracked `.beads/` path and a `.beads` directory in the base worktree fail
  # the scan. The `.git` metadata and a clone under the ignored `repos/` root do
  # not count as base ledger paths.
  fixture="$ROOT/beads-fixture"
  mkdir -p "$fixture/.beads" "$fixture/repos/clone/.beads"
  printf 'issue-prefix: fixture\n' >"$fixture/.beads/config.yaml"
  printf 'ignored clone fixture\n' >"$fixture/repos/clone/.beads/marker"
  printf '/repos/\n' >"$fixture/.gitignore"
  git init -q "$fixture"
  git -C "$fixture" add .beads/config.yaml .gitignore
  run_capture "$ROOT/beads-fixture.out" "$ROOT/beads-fixture.err" \
    static_privacy_scan "$fixture"
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "static-privacy: tracked .beads fixture fails the scan"
  else
    bad "static-privacy: tracked .beads fixture fails the scan"
  fi
  assert_mentions "static-privacy: tracked .beads path" "$RUN_STDERR" \
    "PRIVACY tracked-beads: .beads/config.yaml"
  assert_mentions "static-privacy: base .beads directory" "$RUN_STDERR" \
    "PRIVACY beads-directory: .beads"
  if printf '%s\n' "$RUN_STDERR" | grep -qF 'repos/clone/.beads'; then
    bad "static-privacy: ignored clone .beads directory is excluded"
  else
    pass "static-privacy: ignored clone .beads directory is excluded"
  fi
  if printf '%s\n' "$RUN_STDERR" | grep -qF 'PRIVACY beads-directory: .git'; then
    bad "static-privacy: .git metadata is not a ledger directory"
  else
    pass "static-privacy: .git metadata is not a ledger directory"
  fi

  # The documented invocation supplies the real name out of band
  # (DRAFTING_REAL_NAME or DRAFTING_REAL_NAME_FILE). After the fixture cases, the
  # scan must still run against the real worktree with that name and not skip it.
  if [ -n "$saved_real_name" ] || [ -n "$saved_real_name_file" ]; then
    export DRAFTING_REAL_NAME="$saved_real_name"
    export DRAFTING_REAL_NAME_FILE="$saved_real_name_file"
    run_capture "$ROOT/operator-scan.out" "$ROOT/operator-scan.err" \
      static_privacy_scan "$REPO"
    assert_exit "static-privacy: operator real name scans the real worktree" 0
    if printf '%s\n' "$RUN_STDOUT" | grep -qF 'SKIP real-name check'; then
      bad "static-privacy: operator real name is not skipped"
    else
      pass "static-privacy: operator real name is not skipped"
    fi

    # Read the operator's value only to prove it is never echoed. It is never
    # printed, including by the failure labels below.
    operator_name="$saved_real_name"
    if [ -z "$operator_name" ] && [ -f "$saved_real_name_file" ] &&
      [ -r "$saved_real_name_file" ]; then
      IFS= read -r operator_name <"$saved_real_name_file" || true
      operator_name="${operator_name%$'\r'}"
    fi
    if [ -n "$operator_name" ] &&
      printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qF -- "$operator_name"; then
      bad "static-privacy: operator real name stays out of the diagnostics"
    else
      pass "static-privacy: operator real name stays out of the diagnostics"
    fi
    if printf '%s\n' "$RUN_STDOUT$RUN_STDERR" | grep -qE '^PRIVACY [a-z-]+: '; then
      bad "static-privacy: operator real name scan hides matching content"
    else
      pass "static-privacy: operator real name scan hides matching content"
    fi
  fi
}

# With no arguments run every case; named arguments still select cases.
if [ "$#" -eq 0 ]; then
  set -- helper fallback-path fallback-ignore store-capability \
    store-registry store-routing repo-visibility example-config precedence \
    invalid-config store-config multi-store-config multi-store-invalid multi-store-path multi-store-layout multi-store-metadata multi-store-init multi-store-ensure local-mode local-register local-fallback \
    path-readonly store-path status multi-store-status multi-store-check store-status check store-check \
    init-remote init-store ensure-layout ensure-store \
    redaction credential-origin store-failures \
    stale-stamp parallel-init detached static-privacy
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
    multi-store-config) case_multi_store_config ;;
    multi-store-invalid) case_multi_store_invalid ;;
    multi-store-path) case_multi_store_path ;;
    multi-store-layout) case_multi_store_layout ;;
    multi-store-metadata) case_multi_store_metadata ;;
    multi-store-init) case_multi_store_init ;;
    multi-store-ensure) case_multi_store_ensure ;;
    local-mode) case_local_mode ;;
    local-register) case_local_register ;;
    local-fallback) case_local_fallback ;;
    path-readonly) case_path_readonly ;;
    store-path) case_store_path ;;
    status) case_status ;;
    multi-store-status) case_multi_store_status ;;
    multi-store-check) case_multi_store_check ;;
    store-status) case_store_status ;;
    check) case_check ;;
    store-check) case_store_check ;;
    init-remote) case_init_remote ;;
    init-store) case_init_store ;;
    ensure-layout) case_ensure_layout ;;
    ensure-store) case_ensure_store ;;
    redaction) case_redaction ;;
    credential-origin) case_credential_origin ;;
    store-failures) case_store_failures ;;
    stale-stamp) case_stale_stamp ;;
    parallel-init) case_parallel_init ;;
    detached) case_detached ;;
    static-privacy) case_static_privacy ;;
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
