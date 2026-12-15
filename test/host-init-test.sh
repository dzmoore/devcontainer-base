#!/usr/bin/env bash
# Focused test for host-init.sh's .drafting handling.
#
# The suite runs the real host-init.sh from a disposable project root under
# /tmp/opencode with a fake `stat`, `chmod`, and `git` prepended to PATH, so the
# caller's HOME, the real /workspace, and the real .drafting are never touched.
# The fake chmod fails only for the fixture .drafting path and otherwise defers
# to the real chmod, and the fake stat models GNU and BSD mode/owner output.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_INIT="$REPO_ROOT/.devcontainer/host-init.sh"
SMOKE="$REPO_ROOT/test/devcontainer-smoke.sh"
WORK_ROOT="/tmp/opencode/host-init-test-$$"
REAL_CHMOD="$(command -v chmod)"

umask 077
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

cleanup() { rm -rf -- "$WORK_ROOT"; }
trap cleanup EXIT
trap 'exit 130' INT TERM

rm -rf -- "$WORK_ROOT"
mkdir -p "$WORK_ROOT/bin"

# Fake chmod: log every call; fail only when an argument is the fixture
# .drafting path; otherwise defer to the real chmod so mode changes are real.
cat >"$WORK_ROOT/bin/chmod" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_LOG_DIR}/chmod.log"
for arg in "$@"; do
  if [ -n "${FAKE_DRAFTING_PATH:-}" ] && [ "$arg" = "$FAKE_DRAFTING_PATH" ]; then
    if [ "${FAKE_CHMOD_RC:-0}" -ne 0 ]; then
      exit "${FAKE_CHMOD_RC}"
    fi
  fi
done
exec "${REAL_CHMOD:-/usr/bin/chmod}" "$@"
SH

# Fake stat: FAKE_STAT_FLAVOR selects GNU (-c) success, BSD (-f) success with a
# GNU usage failure, or both forms failing while the GNU error goes to stderr.
cat >"$WORK_ROOT/bin/stat" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${FAKE_LOG_DIR}/stat.log"
flavor="${FAKE_STAT_FLAVOR:-gnu}"
mode="${FAKE_STAT_MODE:-700}"
owner="${FAKE_STAT_OWNER:-alice:staff}"
case "${1:-}" in
  -c)
    case "$flavor" in
      gnu)
        case "${2:-}" in
          %a) printf '%s\n' "$mode" ;;
          '%U:%G') printf '%s\n' "$owner" ;;
          *) exit 1 ;;
        esac
        ;;
      *)
        printf 'stat: illegal option -- c\n' >&2
        exit 1
        ;;
    esac
    ;;
  -f)
    case "$flavor" in
      bsd)
        case "${2:-}" in
          %Lp) printf '%s\n' "$mode" ;;
          '%Su:%Sg') printf '%s\n' "$owner" ;;
          *) exit 1 ;;
        esac
        ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
SH

# Fake git: force host-init's best-effort exclude block to be a no-op.
cat >"$WORK_ROOT/bin/git" <<'SH'
#!/usr/bin/env bash
exit 1
SH
chmod +x "$WORK_ROOT/bin/chmod" "$WORK_ROOT/bin/stat" "$WORK_ROOT/bin/git"

mode_of() {
  python3 - "$1" <<'PY'
import os, sys
print(format(os.stat(sys.argv[1]).st_mode & 0o777, 'o'))
PY
}

# --- wiring ---------------------------------------------------------------
if [ -f "$HOST_INIT" ]; then
  pass "host-init.sh exists"
else
  bad "host-init.sh exists"
fi
if bash -n "$HOST_INIT"; then
  pass "host-init.sh has valid bash syntax"
else
  bad "host-init.sh has valid bash syntax"
fi
if grep -qF -- 'say "T1j host-init"' "$SMOKE" &&
  grep -qF -- 'bash "$SCRIPT_DIR/host-init-test.sh"' "$SMOKE"; then
  pass "static suite wires this suite in as T1j host-init"
else
  bad "static suite wires this suite in as T1j host-init"
fi

start_case() {
  local name="$1"
  CASE_ROOT="$WORK_ROOT/$name"
  PROJ="$CASE_ROOT/proj"
  HOME="$CASE_ROOT/home"
  HOST_CONFIG_DIR="$CASE_ROOT/host-config"
  FAKE_LOG_DIR="$CASE_ROOT/logs"
  mkdir -p "$PROJ/.devcontainer" "$HOME" "$FAKE_LOG_DIR"
  cp "$HOST_INIT" "$PROJ/.devcontainer/host-init.sh"
  DRAFTING="$PROJ/.drafting"
  export HOME HOST_CONFIG_DIR FAKE_LOG_DIR
  export FAKE_DRAFTING_PATH="$DRAFTING"
  export FAKE_CHMOD_RC=0 FAKE_STAT_FLAVOR=gnu
  export FAKE_STAT_MODE=700 FAKE_STAT_OWNER='alice:staff'
  : >"$FAKE_LOG_DIR/chmod.log"
  : >"$FAKE_LOG_DIR/stat.log"
}

run_host_init() {
  OUT_FILE="$CASE_ROOT/stdout"
  ERR_FILE="$CASE_ROOT/stderr"
  RUN_RC=0
  FAKE_DRAFTING_PATH="$DRAFTING" \
    REAL_CHMOD="$REAL_CHMOD" \
    PATH="$WORK_ROOT/bin:$PATH" \
    DEVCONTAINER_HOST_CONFIG_DIR="$HOST_CONFIG_DIR" \
    bash "$PROJ/.devcontainer/host-init.sh" >"$OUT_FILE" 2>"$ERR_FILE" || RUN_RC=$?
  OUT="$(cat "$OUT_FILE")"
  ERR="$(cat "$ERR_FILE")"
}

chmod_hit() {
  grep -qF -- "$DRAFTING" "$FAKE_LOG_DIR/chmod.log" 2>/dev/null
}

note_count() {
  printf '%s\n' "$OUT" |
    grep -cF -- 'host-init: note: store-backed drafting config present; the .drafting fallback is inactive' || true
}

# --- store-backed config: absent fallback stays absent ----------------------
start_case store-backed
touch "$PROJ/.devcontainer/drafting.json"
run_host_init
if [ ! -e "$DRAFTING" ]; then
  pass "store-backed: .drafting not created"
else
  bad "store-backed: .drafting was created or repaired"
fi
if [ "$(note_count)" -eq 1 ]; then
  pass "store-backed: printed exactly one note line"
else
  bad "store-backed: expected exactly one note line (got $(note_count))"
fi
if ! chmod_hit; then
  pass "store-backed: chmod was not attempted"
else
  bad "store-backed: chmod was attempted"
fi
if ! printf '%s\n' "$ERR" | grep -qF -- 'warning:'; then
  pass "store-backed: printed no warning"
else
  bad "store-backed: printed a warning"
fi

# --- store-backed config: a stale 755 fallback is untouched -----------------
start_case store-backed-stale
touch "$PROJ/.devcontainer/drafting.json"
mkdir -m 700 -- "$DRAFTING"
/usr/bin/chmod 755 "$DRAFTING"
printf 'keep\n' >"$DRAFTING/sentinel"
run_host_init
if [ "$(mode_of "$DRAFTING")" = 755 ]; then
  pass "store-backed stale: .drafting mode untouched"
else
  bad "store-backed stale: .drafting mode changed (got $(mode_of "$DRAFTING"))"
fi
if [ -f "$DRAFTING/sentinel" ]; then
  pass "store-backed stale: .drafting contents untouched"
else
  bad "store-backed stale: .drafting contents were touched"
fi
if [ "$(note_count)" -eq 1 ]; then
  pass "store-backed stale: printed exactly one note line"
else
  bad "store-backed stale: expected exactly one note line (got $(note_count))"
fi
if ! chmod_hit; then
  pass "store-backed stale: chmod was not attempted"
else
  bad "store-backed stale: chmod was attempted"
fi

# --- no store-backed config: the fallback is created as 700 -----------------
start_case absent
run_host_init
if [ -d "$DRAFTING" ] && [ "$(mode_of "$DRAFTING")" = 700 ]; then
  pass "absent: .drafting created with mode 700"
else
  bad "absent: .drafting was not created with mode 700"
fi
if [ "$(note_count)" -eq 0 ]; then
  pass "absent: printed no store-backed note"
else
  bad "absent: printed a store-backed note"
fi

# --- already 700 with a failing chmod: no attempt, no warning ---------------
start_case existing-700
mkdir -m 700 -- "$DRAFTING"
export FAKE_CHMOD_RC=1
run_host_init
if ! chmod_hit; then
  pass "existing 700 + failing chmod: chmod was not attempted"
else
  bad "existing 700 + failing chmod: chmod was attempted"
fi
if ! printf '%s\n' "$ERR" | grep -qF -- 'could not set mode 700'; then
  pass "existing 700 + failing chmod: printed no warning"
else
  bad "existing 700 + failing chmod: printed a warning"
fi
if [ "$RUN_RC" -eq 0 ]; then
  pass "existing 700 + failing chmod: host-init exited 0"
else
  bad "existing 700 + failing chmod: host-init exited $RUN_RC"
fi

# --- stale 755 with a failing chmod: actionable warning ---------------------
start_case stale-fail
mkdir -m 700 -- "$DRAFTING"
/usr/bin/chmod 755 "$DRAFTING"
export FAKE_CHMOD_RC=1 FAKE_STAT_MODE=755 FAKE_STAT_OWNER='alice:staff'
run_host_init
if printf '%s\n' "$ERR" | grep -qF -- 'could not set mode 700 on'; then
  pass "755 + failing chmod: warned about the failure"
else
  bad "755 + failing chmod: did not warn about the failure"
fi
missing=''
for needle in 'sudo chown -R' 'chmod 700' "$DRAFTING" '755' 'alice:staff' "$(id -un)"; do
  if ! printf '%s\n' "$ERR" | grep -qF -- "$needle"; then
    missing="$missing $needle"
  fi
done
if [ -z "$missing" ]; then
  pass "755 + failing chmod: warning names the fix and observed mode/owner"
else
  bad "755 + failing chmod: warning is missing:$missing"
fi
if [ "$RUN_RC" -eq 0 ]; then
  pass "755 + failing chmod: host-init exited 0"
else
  bad "755 + failing chmod: host-init exited $RUN_RC"
fi

# --- stale 755 with a succeeding chmod: repaired to 700 ---------------------
start_case stale-pass
mkdir -m 700 -- "$DRAFTING"
/usr/bin/chmod 755 "$DRAFTING"
export FAKE_STAT_MODE=755
run_host_init
if [ "$(mode_of "$DRAFTING")" = 700 ]; then
  pass "755 + succeeding chmod: repaired to mode 700"
else
  bad "755 + succeeding chmod: mode is $(mode_of "$DRAFTING")"
fi
if ! printf '%s\n' "$ERR" | grep -qF -- 'could not set mode 700'; then
  pass "755 + succeeding chmod: printed no warning"
else
  bad "755 + succeeding chmod: printed a warning"
fi

# --- BSD stat flavor: 700 is recognized and chmod is skipped -----------------
start_case bsd-stat
mkdir -m 700 -- "$DRAFTING"
export FAKE_STAT_FLAVOR=bsd FAKE_CHMOD_RC=1
run_host_init
if ! chmod_hit; then
  pass "BSD stat: mode 700 recognized, chmod skipped"
else
  bad "BSD stat: chmod was attempted"
fi
if ! printf '%s\n' "$ERR" | grep -qF -- 'stat: illegal option'; then
  pass "BSD stat: GNU usage error silenced"
else
  bad "BSD stat: GNU usage error leaked to output"
fi
if [ "$RUN_RC" -eq 0 ]; then
  pass "BSD stat: host-init exited 0"
else
  bad "BSD stat: host-init exited $RUN_RC"
fi

# --- GNU usage failure with no BSD fallback: stderr stays silenced ----------
start_case gnu-fail
mkdir -m 700 -- "$DRAFTING"
/usr/bin/chmod 755 "$DRAFTING"
export FAKE_STAT_FLAVOR=gnu-fail FAKE_CHMOD_RC=0
run_host_init
if printf '%s\n%s\n' "$OUT" "$ERR" | grep -qF -- 'stat: illegal option'; then
  bad "GNU failure: stat error leaked to output"
else
  pass "GNU failure: stat error silenced"
fi
if [ "$RUN_RC" -eq 0 ]; then
  pass "GNU failure: host-init exited 0"
else
  bad "GNU failure: host-init exited $RUN_RC"
fi

# --- host-config dirs still chmod to 700 when only .drafting would fail -----
start_case host-config
export FAKE_CHMOD_RC=1
run_host_init
config_missing=''
for dir in "$HOST_CONFIG_DIR" "$HOST_CONFIG_DIR/secrets"; do
  if [ ! -d "$dir" ] || [ "$(mode_of "$dir")" != 700 ]; then
    config_missing="$config_missing $dir"
  fi
done
if [ -z "$config_missing" ]; then
  pass "host-config: dirs and secrets are mode 700"
else
  bad "host-config: dirs not mode 700:$config_missing"
fi
if grep -qF -- "$HOST_CONFIG_DIR" "$FAKE_LOG_DIR/chmod.log"; then
  pass "host-config: chmod was attempted for the host config dirs"
else
  bad "host-config: chmod was not attempted for the host config dirs"
fi

# --- symlinked .drafting: untouched with the existing warning ---------------
start_case symlink
target="$CASE_ROOT/target"
mkdir -p -- "$target"
ln -s "$target" "$DRAFTING"
run_host_init
if [ -L "$DRAFTING" ] && [ -d "$target" ]; then
  pass "symlink: .drafting and its target are untouched"
else
  bad "symlink: .drafting or its target was touched"
fi
if printf '%s\n' "$ERR" | grep -qF -- 'is a symlink; leaving it untouched'; then
  pass "symlink: printed the existing warning"
else
  bad "symlink: did not print the existing warning"
fi
if ! chmod_hit; then
  pass "symlink: chmod was not attempted"
else
  bad "symlink: chmod was attempted"
fi

# --- regular-file .drafting: untouched with the existing warning ------------
start_case regular-file
printf 'keep\n' >"$DRAFTING"
run_host_init
if [ -f "$DRAFTING" ] && [ "$(cat "$DRAFTING")" = 'keep' ]; then
  pass "regular file: .drafting is untouched"
else
  bad "regular file: .drafting was touched"
fi
if printf '%s\n' "$ERR" | grep -qF -- 'exists and is not a directory; leaving it untouched'; then
  pass "regular file: printed the existing warning"
else
  bad "regular file: did not print the existing warning"
fi
if ! chmod_hit; then
  pass "regular file: chmod was not attempted"
else
  bad "regular file: chmod was attempted"
fi

# --- store-backed + symlinked .drafting: note and warning, untouched --------
start_case store-backed-symlink
touch "$PROJ/.devcontainer/drafting.json"
target="$CASE_ROOT/target"
mkdir -p -- "$target"
ln -s "$target" "$DRAFTING"
run_host_init
if [ -L "$DRAFTING" ] && [ -d "$target" ]; then
  pass "store-backed symlink: .drafting and its target are untouched"
else
  bad "store-backed symlink: .drafting or its target was touched"
fi
if [ "$(note_count)" -eq 1 ]; then
  pass "store-backed symlink: printed exactly one note line"
else
  bad "store-backed symlink: expected exactly one note line (got $(note_count))"
fi
if printf '%s\n' "$ERR" | grep -qF -- 'is a symlink; leaving it untouched'; then
  pass "store-backed symlink: printed the symlink warning"
else
  bad "store-backed symlink: did not print the symlink warning"
fi
if ! chmod_hit; then
  pass "store-backed symlink: chmod was not attempted"
else
  bad "store-backed symlink: chmod was attempted"
fi

# --- store-backed + regular-file .drafting: note and warning, untouched -----
start_case store-backed-file
touch "$PROJ/.devcontainer/drafting.json"
printf 'keep\n' >"$DRAFTING"
run_host_init
if [ -f "$DRAFTING" ] && [ "$(cat "$DRAFTING")" = 'keep' ]; then
  pass "store-backed regular file: .drafting is untouched"
else
  bad "store-backed regular file: .drafting was touched"
fi
if [ "$(note_count)" -eq 1 ]; then
  pass "store-backed regular file: printed exactly one note line"
else
  bad "store-backed regular file: expected exactly one note line (got $(note_count))"
fi
if printf '%s\n' "$ERR" | grep -qF -- 'exists and is not a directory; leaving it untouched'; then
  pass "store-backed regular file: printed the non-directory warning"
else
  bad "store-backed regular file: did not print the non-directory warning"
fi
if ! chmod_hit; then
  pass "store-backed regular file: chmod was not attempted"
else
  bad "store-backed regular file: chmod was attempted"
fi

if [ "$fail" -ne 0 ]; then
  echo "HOST-INIT TEST FAILED" >&2
  exit 1
fi
echo "HOST-INIT TEST PASSED"
