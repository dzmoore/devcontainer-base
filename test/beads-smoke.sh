#!/usr/bin/env bash
# Hermetic smoke suite for the Beads ledger helper. Every case runs against
# disposable fixtures under /tmp/opencode with an isolated HOME, XDG roots, and
# TMPDIR, a fake sibling `drafting`, and a fake `bd` on PATH, so it never reaches
# the real drafting store, the OpenSpec registry, or a real `bd`. With no
# arguments every authored case runs; name cases to select them.
set -euo pipefail

export OPENSPEC_TELEMETRY=0
export DO_NOT_TRACK=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
KEEP="${KEEP:-0}"

# Capture the ambient roots before isolation so the harness can prove nothing
# wrote through them. These values are only compared; the suite never reads or
# writes the store or registry behind them.
AMBIENT_HOME="${HOME:-}"
AMBIENT_XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-}"
AMBIENT_XDG_DATA_HOME="${XDG_DATA_HOME:-}"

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
BASE=""
STORE=""
FAKE_BIN=""
FAKE_STORE_ROOT=""
FAKE_STORE_ID="beads-smoke-store"
FAKE_BD_LOG=""
FAKE_DRAFTING_LOG=""

# Create a fresh temp root under /tmp/opencode and export the isolated
# HOME/XDG/TMPDIR set. Later fixtures and fakes live under ROOT.
new_isolated_root() {
  mkdir -p /tmp/opencode
  ROOT="$(mktemp -d /tmp/opencode/beads-smoke.XXXXXX)"
  roots+=("$ROOT")

  export HOME="$ROOT/home"
  export XDG_CONFIG_HOME="$ROOT/config"
  export XDG_DATA_HOME="$ROOT/data"
  export TMPDIR="$ROOT/tmp"
  mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$TMPDIR"

  export FAKE_BD_LOG="$ROOT/fake-bd.log"
  export FAKE_BD_STDIN="$ROOT/fake-bd.stdin"
  export FAKE_DRAFTING_LOG="$ROOT/fake-drafting.log"
  export FAKE_OPENSPEC_LOG="$ROOT/fake-openspec.log"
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

# Commit the fixture tree with a local identity so no global Git config is read.
fixture_commit() {
  local dir="$1" message="$2"
  git -C "$dir" add -A
  git -C "$dir" -c user.name='Beads Smoke' \
    -c user.email='beads-smoke@example.invalid' \
    commit -q -m "$message"
}

# Create the public base checkout fixture: a Git repo with an empty
# .devcontainer/bin/ and its own origin. An optional directory models a base
# worktree elsewhere in the workspace tree.
make_base_fixture() {
  BASE="${1:-$ROOT/base}"
  mkdir -p "$BASE/.devcontainer/bin"
  git init -q "$BASE"
  printf '# base fixture\n' >"$BASE/README.md"
  fixture_commit "$BASE" 'base fixture'
  git init -q --bare "$ROOT/base-origin.git"
  git -C "$BASE" remote add origin "$ROOT/base-origin.git"
}

# Create the store fixture outside the base: a Git repo with openspec/,
# .openspec-store/store.yaml, its own origin, core.hooksPath=.githooks, and
# executable pre-commit/pre-push hooks. An optional directory models a store
# under another part of the workspace tree.
make_store_fixture() {
  STORE="${1:-$ROOT/store}"
  mkdir -p "$STORE/openspec" "$STORE/.openspec-store" "$STORE/.githooks"
  printf '# store openspec root\n' >"$STORE/openspec/README.md"
  printf 'version: 1\nid: %s\n' "$FAKE_STORE_ID" \
    >"$STORE/.openspec-store/store.yaml"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$STORE/.githooks/pre-commit"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$STORE/.githooks/pre-push"
  chmod 700 "$STORE/.githooks/pre-commit" "$STORE/.githooks/pre-push"

  git init -q "$STORE"
  git -C "$STORE" config core.hooksPath .githooks
  fixture_commit "$STORE" 'store fixture'
  git init -q --bare "$ROOT/store-origin.git"
  git -C "$STORE" remote add origin "$ROOT/store-origin.git"

  FAKE_STORE_ROOT="$STORE"
  FAKE_DRAFTING_ROOT="$STORE"
  export FAKE_STORE_ROOT FAKE_STORE_ID FAKE_DRAFTING_ROOT
}

# Create the real store shape: a store at `stores/<id>` nested inside a separate
# drafting repository. The store root is a subdirectory of the Git top level, so
# Git reports commit paths relative to that top level. The store metadata and
# hooks live in the nested store; the origin and hooks path belong to the parent
# repository.
make_nested_store_fixture() {
  local parent="${1:-$ROOT/drafting-repo}"
  STORE="$parent/stores/$FAKE_STORE_ID"
  mkdir -p "$STORE/openspec" "$STORE/.openspec-store" "$STORE/.githooks"
  printf '# store openspec root\n' >"$STORE/openspec/README.md"
  printf 'version: 1\nid: %s\n' "$FAKE_STORE_ID" \
    >"$STORE/.openspec-store/store.yaml"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$STORE/.githooks/pre-commit"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$STORE/.githooks/pre-push"
  chmod 700 "$STORE/.githooks/pre-commit" "$STORE/.githooks/pre-push"

  git init -q "$parent"
  git -C "$parent" config core.hooksPath "stores/$FAKE_STORE_ID/.githooks"
  fixture_commit "$parent" 'drafting fixture'
  git init -q --bare "$ROOT/drafting-origin.git"
  git -C "$parent" remote add origin "$ROOT/drafting-origin.git"

  FAKE_STORE_ROOT="$STORE"
  FAKE_DRAFTING_ROOT="$parent"
  export FAKE_STORE_ROOT FAKE_STORE_ID FAKE_DRAFTING_ROOT
}

# Create a store inside a Git repository whose HEAD is unborn, so bd's init
# commit is the repository's root commit and diff-tree needs `--root` to report
# its paths.
make_root_commit_store_fixture() {
  local parent="${1:-$ROOT/store-root}"
  STORE="$parent"
  mkdir -p "$STORE/openspec" "$STORE/.openspec-store"
  printf '# store openspec root\n' >"$STORE/openspec/README.md"
  printf 'version: 1\nid: %s\n' "$FAKE_STORE_ID" \
    >"$STORE/.openspec-store/store.yaml"

  git init -q "$STORE"
  git init -q --bare "$ROOT/store-root-origin.git"
  git -C "$STORE" remote add origin "$ROOT/store-root-origin.git"

  FAKE_STORE_ROOT="$STORE"
  FAKE_DRAFTING_ROOT="$STORE"
  export FAKE_STORE_ROOT FAKE_STORE_ID FAKE_DRAFTING_ROOT
}

# Write the fake sibling `drafting` beside the future helper and the fake `bd`
# into a PATH directory. Both record argv, cwd, and the isolated environment;
# neither ever calls a real binary.
make_fake_bin() {
  FAKE_BIN="$ROOT/bin"
  mkdir -p "$FAKE_BIN"

  cat >"$FAKE_BIN/bd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${FAKE_BD_LOG:-}" ]; then
  {
    printf 'argv:'
    printf ' %q' "$@"
    printf '\n'
    printf 'cwd: %s\n' "$PWD"
    printf 'HOME: %s\n' "${HOME:-}"
    printf 'XDG_CONFIG_HOME: %s\n' "${XDG_CONFIG_HOME:-}"
    printf 'XDG_DATA_HOME: %s\n' "${XDG_DATA_HOME:-}"
    printf 'TMPDIR: %s\n' "${TMPDIR:-}"
  } >>"$FAKE_BD_LOG"
fi
# Emit one issue verb's controllable result. FAKE_BD_<VERB>_OUT, _ERR, and
# _STATUS override the default success line, stderr, and exit status so a case
# can model credential-bearing output or a failure without a new branch.
fake_emit() {
  local prefix="$1" default_line="$2"
  local out_var="FAKE_BD_${prefix}_OUT"
  local err_var="FAKE_BD_${prefix}_ERR"
  local status_var="FAKE_BD_${prefix}_STATUS"
  if [[ -v $out_var ]]; then
    printf '%s\n' "${!out_var}"
  else
    printf 'fake bd: %s\n' "$default_line"
  fi
  if [[ -v $err_var ]]; then
    printf '%s\n' "${!err_var}" >&2
  fi
  if [[ -v $status_var ]]; then
    exit "${!status_var}"
  fi
}

# Capture an issue body the helper routed through stdin. The helper must put
# `--body-file -` on argv, so the fake reads stdin only when a branch saw it.
capture_stdin_body() {
  if [ "${1:-0}" = "1" ]; then
    if [ -n "${FAKE_BD_STDIN:-}" ]; then
      cat >"$FAKE_BD_STDIN"
    else
      cat >/dev/null
    fi
  fi
}

case "${1:-}" in
  version)
    # FAKE_BD_VERSION sets the reported version; FAKE_BD_VERSION_LINE replaces
    # the whole first line so a case can model unparsable output.
    if [ -n "${FAKE_BD_VERSION_LINE:-}" ]; then
      printf '%s\n' "$FAKE_BD_VERSION_LINE"
    else
      printf 'bd version %s\n' "${FAKE_BD_VERSION:-1.3.4}"
    fi
    ;;
  init)
    # Model bd 1.3.4's auto-commit: parse the two skip flags and an optional
    # prefix, create the four ledger files and the ignored embedded database,
    # append the Beads/Dolt block to the store-root .gitignore, stage that tree,
    # then commit it with hooks disabled. FAKE_BD_INIT_NO_COMMIT=1 stops after
    # staging so a case can model a future bd that leaves the files uncommitted.
    shift
    init_prefix=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --skip-agents | --skip-hooks) ;;
        --prefix)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: --prefix requires a value\n' >&2
            exit 2
          fi
          init_prefix="$2"
          shift
          ;;
        *)
          printf 'fake bd: unknown init option %s\n' "$1" >&2
          exit 2
          ;;
      esac
      shift
    done
    mkdir -p .beads/embeddeddolt
    printf 'issue-prefix: %s\n' "$init_prefix" >.beads/config.yaml
    # FAKE_BD_INIT_CREDENTIAL appends a credential shape to the committed config
    # so a case can prove the helper refuses a credential-bearing ledger file.
    if [ -n "${FAKE_BD_INIT_CREDENTIAL:-}" ]; then
      printf 'credential: %s\n' "$FAKE_BD_INIT_CREDENTIAL" >>.beads/config.yaml
    fi
    printf '{"database":"embeddeddolt","issue_prefix":"%s"}\n' \
      "$init_prefix" >.beads/metadata.json
    # FAKE_BD_INIT_UNIGNORED_DB omits one database directory from both ignore
    # files so a case can prove the helper runs `git check-ignore` after init.
    : >.beads/.gitignore
    for init_db in embeddeddolt dolt proxieddb; do
      if [ "$init_db" != "${FAKE_BD_INIT_UNIGNORED_DB:-}" ]; then
        printf '%s/\n' "$init_db" >>.beads/.gitignore
      fi
    done
    printf 'issues.jsonl\n' >>.beads/.gitignore
    printf '# Beads issue tracking for this store\n' >.beads/README.md
    {
      printf '\n# Beads / Dolt runtime state\n'
      for init_db in embeddeddolt dolt proxieddb; do
        if [ "$init_db" != "${FAKE_BD_INIT_UNIGNORED_DB:-}" ]; then
          printf '.beads/%s/\n' "$init_db"
        fi
      done
      printf '.beads/issues.jsonl\n'
    } >>.gitignore
    # FAKE_BD_INIT_GITIGNORE_CREDENTIAL appends a credential shape to the
    # committed store-root .gitignore so a case can prove the helper scans it.
    if [ -n "${FAKE_BD_INIT_GITIGNORE_CREDENTIAL:-}" ]; then
      printf 'credential: %s\n' "$FAKE_BD_INIT_GITIGNORE_CREDENTIAL" >>.gitignore
    fi
    git add .beads/ .gitignore
    # FAKE_BD_INIT_EXTRA_PATH makes bd commit one out-of-scope path so a case can
    # prove the helper refuses a commit whose paths leave the accepted set.
    if [ -n "${FAKE_BD_INIT_EXTRA_PATH:-}" ]; then
      mkdir -p -- "$(dirname -- "$FAKE_BD_INIT_EXTRA_PATH")"
      printf 'unexpected\n' >"$FAKE_BD_INIT_EXTRA_PATH"
      git add -- "$FAKE_BD_INIT_EXTRA_PATH"
    fi
    printf 'fake bd: init\n'
    # FAKE_BD_INIT_ERR prints a caller-supplied line to stderr so a case can
    # prove the helper redacts bd init's stderr.
    if [ -n "${FAKE_BD_INIT_ERR:-}" ]; then
      printf '%s\n' "$FAKE_BD_INIT_ERR" >&2
    fi
    if [ "${FAKE_BD_INIT_NO_COMMIT:-0}" = "1" ]; then
      printf 'fake bd: init staged without a commit\n'
      exit 0
    fi
    git -c core.hooksPath= -c user.name='Beads Smoke' \
      -c user.email='beads-smoke@example.invalid' \
      commit -q --no-verify -m 'bd init: initialize beads issue tracking'
    # FAKE_BD_INIT_CREDENTIAL_CLEAN_TREE models a bd that commits a credential
    # and then rewrites the working-tree copy clean: the helper must inspect the
    # committed blob, not the working tree.
    if [ -n "${FAKE_BD_INIT_CREDENTIAL:-}" ] &&
      [ "${FAKE_BD_INIT_CREDENTIAL_CLEAN_TREE:-0}" = "1" ]; then
      printf 'issue-prefix: %s\n' "$init_prefix" >.beads/config.yaml
    fi
    # FAKE_BD_INIT_HOOK_CHANGE models bd changing core.hooksPath during init.
    if [ -n "${FAKE_BD_INIT_HOOK_CHANGE:-}" ]; then
      git config core.hooksPath "$FAKE_BD_INIT_HOOK_CHANGE"
    fi
    ;;
  metrics)
    # `bd metrics off` writes only user-global config; it changes no tracked
    # file. The log above already records the argv and cwd.
    # FAKE_BD_METRICS_STATUS makes metrics off fail after a successful init.
    printf 'fake bd: metrics %s\n' "${2:-}"
    # FAKE_BD_METRICS_ERR prints a caller-supplied line to stderr so a case can
    # prove the helper redacts bd metrics off's stderr.
    if [ -n "${FAKE_BD_METRICS_ERR:-}" ]; then
      printf '%s\n' "$FAKE_BD_METRICS_ERR" >&2
    fi
    if [ -n "${FAKE_BD_METRICS_STATUS:-}" ]; then
      exit "$FAKE_BD_METRICS_STATUS"
    fi
    ;;
  create)
    # `beads issue create` maps to `bd create <title> [--body-file -]
    # [--deps V] [--labels V]`. Reject any other argv so the harness proves the
    # helper's exact mapping, and read stdin only for the body flag.
    shift
    create_title=""
    create_body=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --body-file)
          if [ "$#" -lt 2 ] || [ "$2" != "-" ]; then
            printf 'fake bd: create --body-file must be -\n' >&2
            exit 2
          fi
          create_body=1
          shift 2
          ;;
        --deps)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: create --deps requires a value\n' >&2
            exit 2
          fi
          shift 2
          ;;
        --deps=*) shift ;;
        --labels)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: create --labels requires a value\n' >&2
            exit 2
          fi
          shift 2
          ;;
        --labels=*) shift ;;
        -*)
          printf 'fake bd: unexpected create option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          if [ -n "$create_title" ]; then
            printf 'fake bd: create takes exactly one title\n' >&2
            exit 2
          fi
          create_title="$1"
          shift
          ;;
      esac
    done
    if [ -z "$create_title" ]; then
      printf 'fake bd: create requires a title\n' >&2
      exit 2
    fi
    capture_stdin_body "$create_body"
    fake_emit CREATE create
    ;;
  show)
    # `beads issue show` maps to `bd show <id> [--json]` with exactly one id.
    shift
    show_count=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --json) shift ;;
        -*)
          printf 'fake bd: unexpected show option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          show_count=$((show_count + 1))
          shift
          ;;
      esac
    done
    if [ "$show_count" -ne 1 ]; then
      printf 'fake bd: show takes exactly one id\n' >&2
      exit 2
    fi
    fake_emit SHOW show
    ;;
  update)
    # `beads issue update` maps to `bd update <ids...> [--body-file -]
    # [--append-notes TEXT] [--add-label LABEL]...`.
    shift
    update_ids=0
    update_body=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --body-file)
          if [ "$#" -lt 2 ] || [ "$2" != "-" ]; then
            printf 'fake bd: update --body-file must be -\n' >&2
            exit 2
          fi
          update_body=1
          shift 2
          ;;
        --append-notes)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: update --append-notes requires a value\n' >&2
            exit 2
          fi
          shift 2
          ;;
        --append-notes=*) shift ;;
        --add-label)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: update --add-label requires a value\n' >&2
            exit 2
          fi
          shift 2
          ;;
        --add-label=*) shift ;;
        -*)
          printf 'fake bd: unexpected update option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          update_ids=$((update_ids + 1))
          shift
          ;;
      esac
    done
    if [ "$update_ids" -lt 1 ]; then
      printf 'fake bd: update requires at least one id\n' >&2
      exit 2
    fi
    capture_stdin_body "$update_body"
    fake_emit UPDATE update
    ;;
  close)
    # `beads issue close` maps to `bd close <ids...> [--reason TEXT]...`.
    shift
    close_ids=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --reason)
          if [ "$#" -lt 2 ]; then
            printf 'fake bd: close --reason requires a value\n' >&2
            exit 2
          fi
          shift 2
          ;;
        --reason=*) shift ;;
        -*)
          printf 'fake bd: unexpected close option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          close_ids=$((close_ids + 1))
          shift
          ;;
      esac
    done
    if [ "$close_ids" -lt 1 ]; then
      printf 'fake bd: close requires at least one id\n' >&2
      exit 2
    fi
    fake_emit CLOSE close
    ;;
  dep)
    # `beads issue dep <add|remove|list|tree>` maps to bd's dep subcommands with
    # positional operands only: add/remove take a child and a parent, list/tree
    # take one id.
    shift
    dep_sub="${1:-}"
    [ "$#" -eq 0 ] || shift
    dep_count=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -*)
          printf 'fake bd: unexpected dep option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          dep_count=$((dep_count + 1))
          shift
          ;;
      esac
    done
    case "$dep_sub" in
      add | remove)
        if [ "$dep_count" -ne 2 ]; then
          printf 'fake bd: dep %s takes two ids\n' "$dep_sub" >&2
          exit 2
        fi
        ;;
      list | tree)
        if [ "$dep_count" -ne 1 ]; then
          printf 'fake bd: dep %s takes one id\n' "$dep_sub" >&2
          exit 2
        fi
        ;;
      '')
        printf 'fake bd: dep requires a subcommand\n' >&2
        exit 2
        ;;
      *)
        printf 'fake bd: unknown dep command %s\n' "$dep_sub" >&2
        exit 2
        ;;
    esac
    fake_emit DEP dep
    ;;
  list)
    # `beads issue list` maps to `bd list [--json] [--all]`; `status` calls bare
    # list. Reject any other argv so the mapping is exact.
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --json | --all) shift ;;
        *)
          printf 'fake bd: unexpected list option %s\n' "$1" >&2
          exit 2
          ;;
      esac
    done
    # A case supplies credential-bearing stdout/stderr through FAKE_BD_LIST_OUT
    # and FAKE_BD_LIST_ERR, a failure through FAKE_BD_LIST_STATUS, or exact
    # stdout bytes through FAKE_BD_LIST_RAW_FILE. Without them list keeps the
    # generic line the earlier cases assert.
    if [ -n "${FAKE_BD_LIST_RAW_FILE:-}" ]; then
      cat -- "$FAKE_BD_LIST_RAW_FILE"
    elif [ -n "${FAKE_BD_LIST_OUT:-}" ]; then
      printf '%s\n' "$FAKE_BD_LIST_OUT"
    else
      printf 'fake bd: list\n'
    fi
    if [ -n "${FAKE_BD_LIST_ERR:-}" ]; then
      printf '%s\n' "$FAKE_BD_LIST_ERR" >&2
    fi
    if [ -n "${FAKE_BD_LIST_STATUS:-}" ]; then
      exit "$FAKE_BD_LIST_STATUS"
    fi
    ;;
  ready)
    # A case supplies credential-bearing stdout/stderr through FAKE_BD_READY_OUT
    # and FAKE_BD_READY_ERR, a failure through FAKE_BD_READY_STATUS, and an
    # ignored runtime write through FAKE_BD_READY_TOUCH. Without them ready keeps
    # the generic line the earlier cases assert.
    if [ -n "${FAKE_BD_READY_OUT:-}" ]; then
      printf '%s\n' "$FAKE_BD_READY_OUT"
    else
      printf 'fake bd: ready\n'
    fi
    if [ -n "${FAKE_BD_READY_ERR:-}" ]; then
      printf '%s\n' "$FAKE_BD_READY_ERR" >&2
    fi
    if [ "${FAKE_BD_READY_TOUCH:-0}" = "1" ]; then
      mkdir -p .beads
      printf 'local runtime state\n' >.beads/.local_version
    fi
    if [ -n "${FAKE_BD_READY_STATUS:-}" ]; then
      exit "$FAKE_BD_READY_STATUS"
    fi
    ;;
  bootstrap)
    # Model `bd bootstrap`: a case supplies the restored ledger output through
    # FAKE_BD_BOOTSTRAP_OUT/FAKE_BD_BOOTSTRAP_ERR and a failure through
    # FAKE_BD_BOOTSTRAP_STATUS. Without them bootstrap succeeds with the generic
    # line, and its argv/cwd are already recorded in the log above.
    if [ -n "${FAKE_BD_BOOTSTRAP_OUT:-}" ]; then
      printf '%s\n' "$FAKE_BD_BOOTSTRAP_OUT"
    else
      printf 'fake bd: bootstrap\n'
    fi
    if [ -n "${FAKE_BD_BOOTSTRAP_ERR:-}" ]; then
      printf '%s\n' "$FAKE_BD_BOOTSTRAP_ERR" >&2
    fi
    if [ -n "${FAKE_BD_BOOTSTRAP_STATUS:-}" ]; then
      exit "$FAKE_BD_BOOTSTRAP_STATUS"
    fi
    ;;
  dolt)
    # Model `bd dolt push`: a case supplies credential-bearing stdout/stderr
    # through FAKE_BD_PUSH_OUT/FAKE_BD_PUSH_ERR and a failure through
    # FAKE_BD_PUSH_STATUS. Without them the push succeeds with the generic line
    # and its argv/cwd are already recorded in the log above.
    if [ "${2:-}" = "push" ]; then
      if [ -n "${FAKE_BD_PUSH_OUT:-}" ]; then
        printf '%s\n' "$FAKE_BD_PUSH_OUT"
      else
        printf 'fake bd: dolt push\n'
      fi
      if [ -n "${FAKE_BD_PUSH_ERR:-}" ]; then
        printf '%s\n' "$FAKE_BD_PUSH_ERR" >&2
      fi
      if [ -n "${FAKE_BD_PUSH_STATUS:-}" ]; then
        exit "$FAKE_BD_PUSH_STATUS"
      fi
      exit 0
    fi
    printf 'fake bd: %s %s\n' "${1:-}" "${2:-}"
    ;;
  *)
    printf 'fake bd: %s\n' "${1:-}"
    ;;
esac
EOF
  chmod 700 "$FAKE_BIN/bd"

  cat >"$BASE/.devcontainer/bin/drafting" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${FAKE_DRAFTING_LOG:-}" ]; then
  {
    printf 'argv:'
    printf ' %q' "$@"
    printf '\n'
    printf 'cwd: %s\n' "$PWD"
    printf 'HOME: %s\n' "${HOME:-}"
    printf 'XDG_CONFIG_HOME: %s\n' "${XDG_CONFIG_HOME:-}"
    printf 'XDG_DATA_HOME: %s\n' "${XDG_DATA_HOME:-}"
  } >>"$FAKE_DRAFTING_LOG"
fi
if [ "${FAKE_STORE_MISSING:-0}" = "1" ]; then
  exit 4
fi
# FAKE_DRAFTING_ROOT models `drafting path` (the drafting root) for the nested
# repository provenance check.
if [ "${1:-}" = "path" ] && [ "$#" -eq 1 ]; then
  printf '%s\n' "${FAKE_DRAFTING_ROOT:-${FAKE_STORE_ROOT:-}}"
  exit 0
fi
if [ "${1:-}" = "path" ] && [ "${2:-}" = "--store-root" ]; then
  printf '%s\n' "${FAKE_STORE_ROOT:?}"
  exit 0
fi
if [ "${1:-}" = "path" ] && [ "${2:-}" = "--store" ]; then
  # FAKE_STORE_PATH_ID overrides only `path --store` so a case can model a
  # resolver ID that differs from the metadata ID without changing either file.
  printf '%s\n' "${FAKE_STORE_PATH_ID:-${FAKE_STORE_ID:?}}"
  exit 0
fi
printf 'fake drafting: unsupported command %s\n' "$*" >&2
exit 2
EOF
  chmod 700 "$BASE/.devcontainer/bin/drafting"

  # Fake `openspec` for `doctor`: models `store list --json` and
  # `store doctor --json` with the fixture store. Cases flip the environment to
  # model an unregistered store, an unhealthy store, or malformed JSON.
  cat >"$FAKE_BIN/openspec" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${FAKE_OPENSPEC_LOG:-}" ]; then
  {
    printf 'argv:'
    printf ' %q' "$@"
    printf '\n'
  } >>"$FAKE_OPENSPEC_LOG"
fi

# A valid JSON document of the wrong shape (a list) for the parser cases.
if [ "${FAKE_OPENSPEC_ARRAY:-0}" = "1" ]; then
  printf '[]\n'
  exit 0
fi

json_store() {
  printf '"id":"%s","root":"%s"' "${FAKE_STORE_ID:?}" "${FAKE_STORE_ROOT:?}"
}

case "${1:-}" in
  store)
    case "${2:-}" in
      list)
        if [ -n "${FAKE_OPENSPEC_LIST_STATUS:-}" ]; then
          exit "$FAKE_OPENSPEC_LIST_STATUS"
        fi
        if [ "${FAKE_OPENSPEC_MALFORMED:-0}" = "1" ]; then
          printf 'not json\n'
          exit 0
        fi
        if [ "${FAKE_OPENSPEC_NESTED:-0}" = "1" ]; then
          # Valid JSON whose stores list carries a nested list instead of an
          # object, so a parser that assumes objects must fail cleanly.
          printf '{"stores":[[],{%s}],"status":[]}\n' "$(json_store)"
          exit 0
        fi
        if [ "${FAKE_OPENSPEC_UNREGISTERED:-0}" = "1" ]; then
          printf '{"stores":[],"status":[]}\n'
        else
          printf '{"stores":[{%s}],"status":[]}\n' "$(json_store)"
        fi
        ;;
      doctor)
        if [ -n "${FAKE_OPENSPEC_DOCTOR_STATUS:-}" ]; then
          exit "$FAKE_OPENSPEC_DOCTOR_STATUS"
        fi
        if [ "${FAKE_OPENSPEC_MALFORMED:-0}" = "1" ]; then
          printf 'not json\n'
          exit 0
        fi
        if [ "${FAKE_OPENSPEC_NESTED:-0}" = "1" ]; then
          # A nested truthy list where the parser expects an object.
          printf '{"stores":[{"id":"%s","root":"%s","openspec_root":["nested"],"metadata":{},"status":[]}],"status":[]}\n' \
            "${FAKE_STORE_ID:?}" "${FAKE_STORE_ROOT:?}"
          exit 0
        fi
        healthy=true
        valid=true
        status='[]'
        if [ "${FAKE_OPENSPEC_UNHEALTHY:-0}" = "1" ]; then
          healthy=false
          status='[{"severity":"error","message":"broken"}]'
        fi
        if [ "${FAKE_OPENSPEC_INVALID_METADATA:-0}" = "1" ]; then
          valid=false
        fi
        printf '{"stores":[{%s,"openspec_root":{"healthy":%s},"metadata":{"valid":%s},"status":%s}],"status":[]}\n' \
          "$(json_store)" "$healthy" "$valid" "$status"
        ;;
      *)
        printf 'fake openspec: unsupported store command %s\n' "$*" >&2
        exit 2
        ;;
    esac
    ;;
  *)
    printf 'fake openspec: unsupported command %s\n' "$*" >&2
    exit 2
    ;;
esac
EOF
  chmod 700 "$FAKE_BIN/openspec"
}

# Print the logged `cwd:` line of the fake bd invocation whose argv line is
# exactly `argv: <verb>`, so a case can assert where a command ran.
bd_cwd_for() {
  local verb="$1"
  [ -f "$FAKE_BD_LOG" ] || return 0
  awk -v want="argv: $verb" '$0 == want { getline; print; exit }' "$FAKE_BD_LOG"
}

# Count the OK/WARN/FAIL check lines in a doctor output string. The fixed check
# set is eight lines; any header line is not counted.
count_doctor_checks() {
  printf '%s\n' "$1" | grep -Ec '^(OK|WARN|FAIL) ' || true
}

# ---------------------------------------------------------------------------
# Cases
# ---------------------------------------------------------------------------

# The harness self-test: build the fixtures and fakes, then prove the isolation,
# fixture metadata, resolver output, and logger without running the helper.
case_harness() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  # Isolation: every writable root is under /tmp/opencode and differs from the
  # ambient environment.
  local name value
  for name in HOME XDG_CONFIG_HOME XDG_DATA_HOME TMPDIR; do
    value="${!name}"
    case "$value" in
      /tmp/opencode/*) pass "harness: $name is isolated under /tmp/opencode" ;;
      *) bad "harness: $name is isolated under /tmp/opencode (got '$value')" ;;
    esac
  done
  if [ -z "$AMBIENT_HOME" ] || [ "$HOME" != "$AMBIENT_HOME" ]; then
    pass "harness: HOME differs from the ambient HOME"
  else
    bad "harness: HOME differs from the ambient HOME"
  fi
  if [ -z "$AMBIENT_XDG_DATA_HOME" ] ||
    [ "$XDG_DATA_HOME" != "$AMBIENT_XDG_DATA_HOME" ]; then
    pass "harness: XDG_DATA_HOME differs from the ambient value"
  else
    bad "harness: XDG_DATA_HOME differs from the ambient value"
  fi
  case "$ROOT" in
    /tmp/opencode/*) pass "harness: temp root is under /tmp/opencode" ;;
    *) bad "harness: temp root is under /tmp/opencode (got '$ROOT')" ;;
  esac
  case "$(umask)" in
    0077 | 077) pass "harness: umask is 077" ;;
    *) bad "harness: umask is 077 (got '$(umask)')" ;;
  esac

  # Base fixture: a Git repo with .devcontainer/bin and its own origin.
  if [ -d "$BASE/.devcontainer/bin" ] && git -C "$BASE" rev-parse --git-dir >/dev/null 2>&1; then
    pass "harness: base fixture is a Git repo with .devcontainer/bin"
  else
    bad "harness: base fixture is a Git repo with .devcontainer/bin"
  fi
  if [ -n "$(git -C "$BASE" remote get-url origin 2>/dev/null || true)" ]; then
    pass "harness: base fixture has an origin"
  else
    bad "harness: base fixture has an origin"
  fi

  # Store fixture: outside the base, with metadata, an origin, hooks, and the
  # hooks path.
  case "$STORE" in
    "$BASE" | "$BASE"/*)
      bad "harness: store fixture is outside the base fixture"
      ;;
    *)
      pass "harness: store fixture is outside the base fixture"
      ;;
  esac
  if [ "$(git -C "$STORE" rev-parse --show-toplevel)" = "$(cd "$STORE" && pwd)" ]; then
    pass "harness: store fixture is its own Git top level"
  else
    bad "harness: store fixture is its own Git top level"
  fi
  if [ -f "$STORE/.openspec-store/store.yaml" ] &&
    grep -qF "id: $FAKE_STORE_ID" "$STORE/.openspec-store/store.yaml"; then
    pass "harness: store fixture carries .openspec-store/store.yaml"
  else
    bad "harness: store fixture carries .openspec-store/store.yaml"
  fi
  if [ -d "$STORE/openspec" ]; then
    pass "harness: store fixture carries openspec/"
  else
    bad "harness: store fixture carries openspec/"
  fi
  local store_origin base_origin
  store_origin="$(git -C "$STORE" remote get-url origin 2>/dev/null || true)"
  base_origin="$(git -C "$BASE" remote get-url origin 2>/dev/null || true)"
  if [ -n "$store_origin" ] && [ "$store_origin" != "$base_origin" ]; then
    pass "harness: store origin is distinct from the base origin"
  else
    bad "harness: store origin is distinct from the base origin"
  fi
  if [ "$(git -C "$STORE" config --get core.hooksPath)" = ".githooks" ]; then
    pass "harness: store sets core.hooksPath=.githooks"
  else
    bad "harness: store sets core.hooksPath=.githooks"
  fi
  local hook
  for hook in pre-commit pre-push; do
    if [ -x "$STORE/.githooks/$hook" ]; then
      pass "harness: store hook $hook is executable"
    else
      bad "harness: store hook $hook is executable"
    fi
  done

  # Fake sibling drafting: prints the fixture store root, prints the fixture
  # store ID, and exits 4 when FAKE_STORE_MISSING=1.
  local drafting="$BASE/.devcontainer/bin/drafting"
  local out=""
  if out="$("$drafting" path --store-root 2>/dev/null)" &&
    [ "$out" = "$FAKE_STORE_ROOT" ]; then
    pass "harness: fake drafting prints the fixture store root"
  else
    bad "harness: fake drafting prints the fixture store root (got '$out')"
  fi
  if out="$("$drafting" path --store 2>/dev/null)" &&
    [ "$out" = "$FAKE_STORE_ID" ]; then
    pass "harness: fake drafting prints the fixture store ID"
  else
    bad "harness: fake drafting prints the fixture store ID (got '$out')"
  fi
  if FAKE_STORE_MISSING=1 "$drafting" path --store-root >/dev/null 2>&1; then
    bad "harness: fake drafting exits 4 when the store is missing"
  else
    local missing_status=$?
    if [ "$missing_status" -eq 4 ]; then
      pass "harness: fake drafting exits 4 when the store is missing"
    else
      bad "harness: fake drafting exits 4 when the store is missing (got $missing_status)"
    fi
  fi

  # Fake bd on PATH: records argv, cwd, and environment, and models version.
  export PATH="$FAKE_BIN:$PATH"
  if [ "$(command -v bd)" = "$FAKE_BIN/bd" ]; then
    pass "harness: fake bd shadows any real bd on PATH"
  else
    bad "harness: fake bd shadows any real bd on PATH (got '$(command -v bd)')"
  fi
  local bd_out=""
  if bd_out="$(cd "$STORE" && PATH="$FAKE_BIN:$PATH" bd version 2>/dev/null)" &&
    [ "$bd_out" = "bd version 1.3.4" ]; then
    pass "harness: fake bd models version"
  else
    bad "harness: fake bd models version (got '$bd_out')"
  fi
  if [ -f "$FAKE_BD_LOG" ] && grep -qF 'argv: version' "$FAKE_BD_LOG"; then
    pass "harness: fake bd logs argv"
  else
    bad "harness: fake bd logs argv"
  fi
  if grep -qF "cwd: $STORE" "$FAKE_BD_LOG"; then
    pass "harness: fake bd logs its working directory"
  else
    bad "harness: fake bd logs its working directory"
  fi
  if grep -qF "HOME: $HOME" "$FAKE_BD_LOG" &&
    grep -qF "XDG_DATA_HOME: $XDG_DATA_HOME" "$FAKE_BD_LOG" &&
    grep -qF "TMPDIR: $TMPDIR" "$FAKE_BD_LOG"; then
    pass "harness: fake bd logs the isolated environment"
  else
    bad "harness: fake bd logs the isolated environment"
  fi

  # Real store and registry untouched: the only resolver that ran is the fake
  # sibling, its recorded environment is the isolated one, the fixture store is
  # under the temp root, and no log names an ambient root.
  if [ -n "$FAKE_DRAFTING_LOG" ] && grep -qF 'argv: path --store-root' "$FAKE_DRAFTING_LOG" &&
    grep -qF "HOME: $HOME" "$FAKE_DRAFTING_LOG"; then
    pass "harness: fake sibling drafting records the isolated call"
  else
    bad "harness: fake sibling drafting records the isolated call"
  fi
  case "$FAKE_STORE_ROOT" in
    /tmp/opencode/*) pass "harness: fixture store root is under /tmp/opencode" ;;
    *) bad "harness: fixture store root is under /tmp/opencode (got '$FAKE_STORE_ROOT')" ;;
  esac
  local leak=0
  for name in AMBIENT_HOME AMBIENT_XDG_CONFIG_HOME AMBIENT_XDG_DATA_HOME; do
    value="${!name}"
    [ -n "$value" ] || continue
    if grep -qF -- "$value" "$FAKE_BD_LOG" "$FAKE_DRAFTING_LOG" 2>/dev/null; then
      leak=1
    fi
  done
  if [ "$leak" -eq 0 ]; then
    pass "harness: no fake log names an ambient root (real store/registry untouched)"
  else
    bad "harness: no fake log names an ambient root (real store/registry untouched)"
  fi
  if [ ! -e "$BASE/.beads" ] &&
    ! git -C "$BASE" status --porcelain --untracked-files=all | grep -q '\.beads'; then
    pass "harness: base fixture holds no .beads path"
  else
    bad "harness: base fixture holds no .beads path"
  fi
}

# The helper skeleton contract: help always succeeds and lists the six
# commands, usage errors exit 2, and the sibling `drafting` and `bd`
# prerequisites exit 1 before any store resolution. No command behavior runs.
case_helper() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "helper: .devcontainer/bin/beads exists"
    return 0
  fi
  pass "helper: .devcontainer/bin/beads exists"
  cp -- "$source" "$helper"
  chmod 700 "$helper"

  # A PATH with the ordinary tools but no bd proves help, usage errors, and the
  # bd prerequisite ordering without the CLI present.
  local no_bd="$ROOT/no-bd-bin"
  mkdir -p "$no_bd"
  local tool tool_path
  for tool in bash env readlink dirname python3 git sed grep awk cat; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tool_path" ] || continue
    ln -sf -- "$tool_path" "$no_bd/$tool"
  done
  if [ ! -e "$no_bd/bd" ]; then
    pass "helper: the no-bd PATH hides bd"
  else
    bad "helper: the no-bd PATH hides bd"
  fi

  local out="" status=0 cmd
  run_beads() {
    if "$@" >"$ROOT/run.out" 2>&1; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$ROOT/run.out")"
  }

  # --help succeeds with no bd on PATH and lists every dispatched command.
  run_beads env PATH="$no_bd" "$helper" --help
  if [ "$status" -eq 0 ]; then
    pass "helper: --help exits 0"
  else
    bad "helper: --help exits 0 (got $status)"
  fi
  for cmd in init status ready sync bootstrap doctor issue; do
    if printf '%s\n' "$out" |
      grep -qE "^[[:space:]]*beads $cmd([[:space:]]|$)"; then
      pass "helper: --help lists $cmd"
    else
      bad "helper: --help lists $cmd"
    fi
  done

  # No command and an unknown command are usage errors (exit 2) even with no
  # bd on PATH, because usage errors precede the bd check.
  run_beads env PATH="$no_bd" "$helper"
  if [ "$status" -eq 2 ]; then
    pass "helper: no command exits 2"
  else
    bad "helper: no command exits 2 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF 'Usage:'; then
    pass "helper: no command prints usage"
  else
    bad "helper: no command prints usage"
  fi
  run_beads env PATH="$no_bd" "$helper" frobnicate
  if [ "$status" -eq 2 ]; then
    pass "helper: unknown command exits 2"
  else
    bad "helper: unknown command exits 2 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF 'unknown command'; then
    pass "helper: unknown command is named"
  else
    bad "helper: unknown command is named"
  fi

  # A missing bd exits 1 and names the pinned range even when the resolver is
  # configured to report no store: the bd check runs before store resolution.
  run_beads env PATH="$no_bd" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "helper: missing bd exits 1"
  else
    bad "helper: missing bd exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '>=1.3.4,<2.0'; then
    pass "helper: missing bd names the required range"
  else
    bad "helper: missing bd names the required range"
  fi
  if [ ! -f "$FAKE_DRAFTING_LOG" ] ||
    ! grep -q '^argv:' "$FAKE_DRAFTING_LOG"; then
    pass "helper: missing bd is checked before store resolution"
  else
    bad "helper: missing bd is checked before store resolution"
  fi
  run_beads env FAKE_STORE_MISSING=1 PATH="$no_bd" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "helper: missing bd exits 1 even when no store resolves"
  else
    bad "helper: missing bd exits 1 even when no store resolves (got $status)"
  fi
  if [ ! -f "$FAKE_DRAFTING_LOG" ] ||
    ! grep -q '^argv:' "$FAKE_DRAFTING_LOG"; then
    pass "helper: missing bd with no store never calls the resolver"
  else
    bad "helper: missing bd with no store never calls the resolver"
  fi

  # A missing sibling drafting exits 1 and names the sibling before any bd call.
  mv -- "$BASE/.devcontainer/bin/drafting" "$ROOT/drafting.off"
  run_beads env PATH="$FAKE_BIN:$PATH" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "helper: missing sibling drafting exits 1"
  else
    bad "helper: missing sibling drafting exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '.devcontainer/bin/drafting'; then
    pass "helper: missing sibling names the sibling path"
  else
    bad "helper: missing sibling names the sibling path"
  fi
  if [ ! -f "$FAKE_BD_LOG" ] || ! grep -q '^argv:' "$FAKE_BD_LOG"; then
    pass "helper: missing sibling runs no bd command"
  else
    bad "helper: missing sibling runs no bd command"
  fi

  # help succeeds in any state, even with both prerequisites absent.
  run_beads env PATH="$no_bd" "$helper" help
  if [ "$status" -eq 0 ]; then
    pass "helper: help exits 0 with no bd and no sibling"
  else
    bad "helper: help exits 0 with no bd and no sibling (got $status)"
  fi
  for cmd in init status ready sync bootstrap doctor issue; do
    if printf '%s\n' "$out" |
      grep -qE "^[[:space:]]*beads $cmd([[:space:]]|$)"; then
      pass "helper: help lists $cmd with no prerequisites"
    else
      bad "helper: help lists $cmd with no prerequisites"
    fi
  done
}

# The pinned `bd` gate: 1.3.4 passes, while older, newer, missing, and
# unparsable CLIs exit 1 and name `>=1.3.4,<2.0`. Nothing is downloaded,
# installed, or upgraded.
case_version_gate() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "version-gate: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "version-gate: .devcontainer/bin/beads exists"

  # A guard PATH that records any install or download attempt. The gate must
  # never reach these tools.
  local guard="$ROOT/install-guard-bin"
  mkdir -p "$guard"
  export FAKE_INSTALL_LOG="$ROOT/fake-install.log"
  local tool
  for tool in curl wget go npm brew apt-get pip pip3; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${0##*/}" >>"${FAKE_INSTALL_LOG:?}"\nexit 1\n' \
      >"$guard/$tool"
    chmod 700 "$guard/$tool"
  done

  # A PATH with ordinary tools but no bd models the missing CLI without
  # reaching any real binary.
  local no_bd="$ROOT/no-bd-bin"
  mkdir -p "$no_bd"
  local tool_path
  for tool in bash env readlink dirname python3 git sed grep awk cat; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tool_path" ] || continue
    ln -sf -- "$tool_path" "$no_bd/$tool"
  done
  if [ ! -e "$no_bd/bd" ]; then
    pass "version-gate: the no-bd PATH hides bd"
  else
    bad "version-gate: the no-bd PATH hides bd"
  fi

  local out="" status=0
  run_gate() {
    if "$@" >"$ROOT/run.out" 2>&1; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$ROOT/run.out")"
  }
  local gate_path="$guard:$FAKE_BIN:$PATH"

  # In-range 1.3.4 lines pass the gate and dispatch continues: the optional
  # `v`, and a trailing field after the version, stay accepted because the
  # pattern anchors only at the start.
  local accepted
  for accepted in 'bd version 1.3.4' 'bd version v1.3.4' \
    'bd version 1.3.4 (build 42)'; do
    : >"$FAKE_BD_LOG"
    run_gate env PATH="$gate_path" FAKE_BD_VERSION_LINE="$accepted" \
      "$helper" status
    if grep -q '^argv: version' "$FAKE_BD_LOG" &&
      ! printf '%s\n' "$out" | grep -qF '>=1.3.4,<2.0'; then
      pass "version-gate: 1.3.4 passes the gate ('$accepted')"
    else
      bad "version-gate: 1.3.4 passes the gate ('$accepted', got '$out')"
    fi
  done

  # Older and newer major versions are rejected with the required range.
  local version
  for version in 1.3.3 2.0.0; do
    : >"$FAKE_BD_LOG"
    run_gate env PATH="$gate_path" FAKE_BD_VERSION="$version" "$helper" status
    if [ "$status" -eq 1 ]; then
      pass "version-gate: $version exits 1"
    else
      bad "version-gate: $version exits 1 (got $status)"
    fi
    if printf '%s\n' "$out" | grep -qF '>=1.3.4,<2.0'; then
      pass "version-gate: $version names the required range"
    else
      bad "version-gate: $version names the required range (got '$out')"
    fi
  done

  # An unparsable first line fails closed.
  run_gate env PATH="$gate_path" FAKE_BD_VERSION_LINE='bd version dev-build' \
    "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "version-gate: unparsable output exits 1"
  else
    bad "version-gate: unparsable output exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '>=1.3.4,<2.0'; then
    pass "version-gate: unparsable output names the required range"
  else
    bad "version-gate: unparsable output names the required range (got '$out')"
  fi

  # A missing CLI fails closed with the range and runs nothing.
  : >"$FAKE_BD_LOG"
  run_gate env PATH="$guard:$no_bd" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "version-gate: missing bd exits 1"
  else
    bad "version-gate: missing bd exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '>=1.3.4,<2.0'; then
    pass "version-gate: missing bd names the required range"
  else
    bad "version-gate: missing bd names the required range (got '$out')"
  fi
  if [ ! -s "$FAKE_BD_LOG" ] || ! grep -q '^argv:' "$FAKE_BD_LOG"; then
    pass "version-gate: missing bd runs no bd command"
  else
    bad "version-gate: missing bd runs no bd command"
  fi

  # The gate never installs, downloads, or upgrades: no guard tool ran, and the
  # fake bd saw only `version`.
  if [ ! -e "$FAKE_INSTALL_LOG" ]; then
    pass "version-gate: no install or download is attempted"
  else
    bad "version-gate: no install or download is attempted ($(cat "$FAKE_INSTALL_LOG"))"
  fi
  if ! grep -qE '^argv: (install|upgrade|update)( |$)' "$FAKE_BD_LOG"; then
    pass "version-gate: bd is never asked to install or upgrade"
  else
    bad "version-gate: bd is never asked to install or upgrade"
  fi
}

# Store resolution: the sibling `drafting` resolves the store, a hostile
# `drafting` on PATH is ignored, the store root is not the drafting root, a
# missing sibling and missing metadata exit 1, and resolver exit 4 propagates.
# The helper writes no ledger into the base fixture.
case_store_resolve() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "store-resolve: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "store-resolve: .devcontainer/bin/beads exists"

  # A hostile `drafting` first on PATH resolves a different root and records any
  # call. The helper must ignore it and call the sibling beside itself.
  local hostile_bin="$ROOT/hostile-bin"
  local hostile_store="$ROOT/hostile-store"
  mkdir -p "$hostile_bin" "$hostile_store/.openspec-store"
  printf 'version: 1\nid: hostile\n' >"$hostile_store/.openspec-store/store.yaml"
  export FAKE_HOSTILE_LOG="$ROOT/hostile-drafting.log"
  export FAKE_HOSTILE_STORE_ROOT="$hostile_store"
  cat >"$hostile_bin/drafting" <<'EOF'
#!/usr/bin/env bash
printf 'called: %s\n' "$*" >>"${FAKE_HOSTILE_LOG:?}"
printf '%s\n' "${FAKE_HOSTILE_STORE_ROOT:?}"
EOF
  chmod 700 "$hostile_bin/drafting"

  local out="" status=0
  run_resolve() {
    if (cd "$BASE" && "$@") >"$ROOT/run.out" 2>&1; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$ROOT/run.out")"
  }

  local sibling="$BASE/.devcontainer/bin/drafting"
  local drafting_root
  drafting_root="$(cd "$(dirname -- "$sibling")/../.." && pwd)"

  : >"$FAKE_DRAFTING_LOG"
  : >"$FAKE_BD_LOG"
  run_resolve env PATH="$hostile_bin:$FAKE_BIN:$PATH" "$helper" status

  if [ "$status" -eq 0 ]; then
    pass "store-resolve: status from the base exits 0"
  else
    bad "store-resolve: status from the base exits 0 (got $status: $out)"
  fi
  if grep -qF 'argv: path --store-root' "$FAKE_DRAFTING_LOG"; then
    pass "store-resolve: the sibling drafting is called"
  else
    bad "store-resolve: the sibling drafting is called"
  fi
  if [ ! -e "$FAKE_HOSTILE_LOG" ]; then
    pass "store-resolve: a hostile PATH drafting is ignored"
  else
    bad "store-resolve: a hostile PATH drafting is ignored ($(cat "$FAKE_HOSTILE_LOG"))"
  fi
  if [ "$FAKE_STORE_ROOT" != "$drafting_root" ] &&
    [ "${FAKE_STORE_ROOT#"$drafting_root"/}" = "$FAKE_STORE_ROOT" ]; then
    pass "store-resolve: the store root differs from the drafting root"
  else
    bad "store-resolve: the store root differs from the drafting root (store '$FAKE_STORE_ROOT', drafting '$drafting_root')"
  fi
  if [ "$(bd_cwd_for list)" = "cwd: $STORE" ]; then
    pass "store-resolve: bd runs at the store root, not the drafting root"
  else
    bad "store-resolve: bd runs at the store root, not the drafting root (got '$(bd_cwd_for list)')"
  fi
  if printf '%s\n' "$out" | grep -qF 'fake bd: list'; then
    pass "store-resolve: status passes bd list output through"
  else
    bad "store-resolve: status passes bd list output through (got '$out')"
  fi

  # A missing sibling exits 1, names the sibling, and runs no store command.
  : >"$FAKE_BD_LOG"
  mv -- "$sibling" "$ROOT/drafting.off"
  run_resolve env PATH="$FAKE_BIN:$PATH" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "store-resolve: a missing sibling drafting exits 1"
  else
    bad "store-resolve: a missing sibling drafting exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '.devcontainer/bin/drafting'; then
    pass "store-resolve: a missing sibling names the sibling path"
  else
    bad "store-resolve: a missing sibling names the sibling path (got '$out')"
  fi
  if ! grep -q '^argv: list' "$FAKE_BD_LOG"; then
    pass "store-resolve: a missing sibling runs no bd store command"
  else
    bad "store-resolve: a missing sibling runs no bd store command"
  fi
  mv -- "$ROOT/drafting.off" "$sibling"

  # The resolved root without readable metadata exits 1 and runs no store
  # command; the version gate has already run, so only `list` is forbidden.
  local no_meta="$ROOT/no-metadata"
  mkdir -p "$no_meta"
  : >"$FAKE_BD_LOG"
  run_resolve env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$no_meta" \
    "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "store-resolve: missing metadata exits 1"
  else
    bad "store-resolve: missing metadata exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF '.openspec-store/store.yaml'; then
    pass "store-resolve: missing metadata names store.yaml"
  else
    bad "store-resolve: missing metadata names store.yaml (got '$out')"
  fi
  if ! grep -q '^argv: list' "$FAKE_BD_LOG"; then
    pass "store-resolve: missing metadata runs no bd store command"
  else
    bad "store-resolve: missing metadata runs no bd store command"
  fi

  # Resolver exit 4 propagates as exit 4 with no store command.
  : >"$FAKE_BD_LOG"
  run_resolve env PATH="$FAKE_BIN:$PATH" FAKE_STORE_MISSING=1 \
    "$helper" status
  if [ "$status" -eq 4 ]; then
    pass "store-resolve: resolver exit 4 propagates"
  else
    bad "store-resolve: resolver exit 4 propagates (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qF 'no drafting store resolved'; then
    pass "store-resolve: resolver exit 4 names the missing store"
  else
    bad "store-resolve: resolver exit 4 names the missing store (got '$out')"
  fi
  if ! grep -q '^argv: list' "$FAKE_BD_LOG"; then
    pass "store-resolve: resolver exit 4 runs no bd store command"
  else
    bad "store-resolve: resolver exit 4 runs no bd store command"
  fi

  if [ ! -e "$BASE/.beads" ]; then
    pass "store-resolve: no .beads path is written to the base fixture"
  else
    bad "store-resolve: no .beads path is written to the base fixture"
  fi
}

# No ledger in the base: `beads status` invoked from the base fixture runs the
# fake `bd` with the store root as cwd and leaves no `.beads` path in the base's
# tracked or untracked non-ignored files. An ignored workspace clone root under
# `/repos/` is present but is not part of the base repository.
case_no_base_data() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "no-base-data: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "no-base-data: .devcontainer/bin/beads exists"

  # The real base ignores `/repos/`; model it with a clone that carries its own
  # `.beads` so the scan proves the exclusion rather than an empty fixture.
  printf '/repos/\n' >>"$BASE/.gitignore"
  mkdir -p "$BASE/repos/clone/.beads"
  printf 'ignored workspace clone fixture\n' >"$BASE/repos/clone/.beads/marker"

  local out="" status=0
  run_status() {
    if (cd "$BASE" && "$@") >"$ROOT/run.out" 2>&1; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$ROOT/run.out")"
  }

  : >"$FAKE_BD_LOG"
  run_status env PATH="$FAKE_BIN:$PATH" "$helper" status

  if [ "$status" -eq 0 ]; then
    pass "no-base-data: status from the base exits 0"
  else
    bad "no-base-data: status from the base exits 0 (got $status: $out)"
  fi
  if grep -q '^argv: list' "$FAKE_BD_LOG"; then
    pass "no-base-data: status runs bd list"
  else
    bad "no-base-data: status runs bd list"
  fi
  if [ "$(bd_cwd_for list)" = "cwd: $STORE" ]; then
    pass "no-base-data: bd list runs with the store root as cwd"
  else
    bad "no-base-data: bd list runs with the store root as cwd (got '$(bd_cwd_for list)')"
  fi
  if printf '%s\n' "$out" | grep -qF 'fake bd: list'; then
    pass "no-base-data: status passes bd list output through"
  else
    bad "no-base-data: status passes bd list output through (got '$out')"
  fi

  # The ignored clone is still on disk and still ignored; the base-wide scan
  # skips it because it is not part of the base repository's file set.
  if [ -f "$BASE/repos/clone/.beads/marker" ] &&
    git -C "$BASE" check-ignore -q -- "$BASE/repos/clone/.beads/marker"; then
    pass "no-base-data: the workspace clone root is present and ignored"
  else
    bad "no-base-data: the workspace clone root is present and ignored"
  fi
  local leaked=""
  leaked="$(git -C "$BASE" ls-files -co --exclude-standard 2>/dev/null |
    grep -E '(^|/)\.beads(/|$)' || true)"
  if [ -z "$leaked" ]; then
    pass "no-base-data: no .beads path in tracked or untracked non-ignored files"
  else
    bad "no-base-data: no .beads path in tracked or untracked non-ignored files ($leaked)"
  fi
  if [ ! -e "$BASE/.beads" ]; then
    pass "no-base-data: the base fixture holds no .beads directory"
  else
    bad "no-base-data: the base fixture holds no .beads directory"
  fi
}

# Provenance: the store must not share the base checkout's Git worktree or
# origin. The check compares Git top levels, not paths, so a separate worktree
# under the workspace clone root passes. A store outside any Git worktree exits
# 1, a store with no origin is allowed, and every refusal runs no bd store
# command.
case_provenance() {
  new_isolated_root

  # Model the real layout: the base checkout is a worktree under
  # <workspace>/repos/.worktrees/, and the store is a separate clone under the
  # same workspace clone root.
  local workspace="$ROOT/workspace/repos"
  make_base_fixture "$workspace/.worktrees/devcontainer-base"
  make_store_fixture "$workspace/example-owner/example-store"
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "provenance: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "provenance: .devcontainer/bin/beads exists"

  local base_top store_top base_origin store_origin
  base_top="$(cd "$BASE" && pwd -P)"
  store_top="$(git -C "$STORE" rev-parse --show-toplevel)"
  base_origin="$(git -C "$BASE" remote get-url origin)"
  store_origin="$(git -C "$STORE" remote get-url origin)"

  local out="" status=0
  run_prov() {
    if (cd "$BASE" && "$@") >"$ROOT/run.out" 2>&1; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$ROOT/run.out")"
  }

  # The pinned version gate runs `bd version` before store resolution, so a
  # refusal may log only that prerequisite; any other bd command means the
  # helper reached the store.
  no_store_command() {
    [ -f "$FAKE_BD_LOG" ] || return 0
    ! grep '^argv:' "$FAKE_BD_LOG" | grep -qvx 'argv: version'
  }
  logged_argv() {
    [ -f "$FAKE_BD_LOG" ] || return 0
    grep '^argv:' "$FAKE_BD_LOG" 2>/dev/null | tr '\n' ' ' || true
  }
  assert_no_store_command() {
    local label="$1"
    if no_store_command; then
      pass "provenance: $label runs no bd store command"
    else
      bad "provenance: $label runs no bd store command ($(logged_argv))"
    fi
  }

  # A small store repo with metadata and no origin, for the cases that add their
  # own origin or leave it unset.
  make_repo_store() {
    local dir="$1" id="$2"
    mkdir -p "$dir/openspec" "$dir/.openspec-store"
    printf 'version: 1\nid: %s\n' "$id" >"$dir/.openspec-store/store.yaml"
    printf '# store\n' >"$dir/README.md"
    git init -q "$dir"
    fixture_commit "$dir" "store $id"
  }

  # A separate clone under the workspace clone root passes: its Git top level
  # differs from the base and its origin is its own. Path containment under the
  # workspace clone root would wrongly refuse it.
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" "$helper" status
  if [ "$status" -eq 0 ] && grep -q '^argv: list' "$FAKE_BD_LOG" &&
    [ "$(bd_cwd_for list)" = "cwd: $STORE" ]; then
    pass "provenance: a separate worktree under the workspace clone root passes"
  else
    bad "provenance: a separate worktree under the workspace clone root passes (got $status: $out)"
  fi
  case "$STORE" in
    "$workspace"/*)
      pass "provenance: the passing store is under the workspace clone root"
      ;;
    *)
      bad "provenance: the passing store is under the workspace clone root"
      ;;
  esac
  if [ "$store_top" != "$base_top" ] && [ "$store_origin" != "$base_origin" ]; then
    pass "provenance: the passing store has its own top level and origin"
  else
    bad "provenance: the passing store has its own top level and origin"
  fi

  # A store whose Git top level equals the base fixture exits 3.
  mkdir -p "$BASE/.openspec-store"
  printf 'version: 1\nid: base-top\n' >"$BASE/.openspec-store/store.yaml"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$BASE" "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a store top level equal to the base exits 3"
  else
    bad "provenance: a store top level equal to the base exits 3 (got $status: $out)"
  fi
  assert_no_store_command "a base top-level refusal"

  # The `.drafting` fallback lives inside the base worktree, so it is refused.
  local fallback="$BASE/.drafting"
  mkdir -p "$fallback/.openspec-store"
  printf 'version: 1\nid: fallback\n' >"$fallback/.openspec-store/store.yaml"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$fallback" "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: the .drafting fallback exits 3"
  else
    bad "provenance: the .drafting fallback exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the .drafting fallback"

  # A separate repository whose origin equals the base origin exits 3 even
  # though its top level differs.
  local origin_match="$workspace/dzmoore/origin-match"
  make_repo_store "$origin_match" origin-match
  git -C "$origin_match" remote add origin "$base_origin"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$origin_match" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a store origin equal to the base origin exits 3"
  else
    bad "provenance: a store origin equal to the base origin exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the origin refusal"

  # A nested repository that carries the base origin exits 3 before any bd
  # call because its top level differs but its origin matches.
  local nested="$BASE/nested-store"
  make_repo_store "$nested" nested
  git -C "$nested" remote add origin "$base_origin"
  if [ "$(git -C "$nested" rev-parse --show-toplevel)" != "$base_top" ] &&
    [ "$(git -C "$nested" remote get-url origin)" = "$base_origin" ]; then
    pass "provenance: the nested repository is a separate top level with the base origin"
  else
    bad "provenance: the nested repository is a separate top level with the base origin"
  fi
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$nested" "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a nested repository carrying the base origin exits 3"
  else
    bad "provenance: a nested repository carrying the base origin exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the nested-repository refusal"

  # F1: equivalent origin forms are normalized before comparison. A base https
  # origin and a store ssh origin for the same host/path still publish to the
  # base ledger, so the store is refused.
  local saved_base_origin="$base_origin"
  local form_store="$workspace/dzmoore/form-store"
  make_repo_store "$form_store" form-store
  git -C "$BASE" remote set-url origin "https://example.invalid/owner/repo.git"
  git -C "$form_store" remote add origin "git@example.invalid:owner/repo.git"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$form_store" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: https vs ssh with the same host/path exits 3"
  else
    bad "provenance: https vs ssh with the same host/path exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the ssh/https origin match"

  # A `.git` suffix and a trailing slash are the same origin.
  git -C "$form_store" remote set-url origin "https://example.invalid/owner/repo/"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$form_store" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a .git suffix and trailing slash still match the base origin"
  else
    bad "provenance: a .git suffix and trailing slash still match the base origin (got $status: $out)"
  fi
  assert_no_store_command "the .git/trailing-slash origin match"

  # A pushurl pointing at the base origin is refused even when the fetch origin
  # is the store's own.
  git -C "$BASE" remote set-url origin "$saved_base_origin"
  git -C "$form_store" remote set-url origin "$ROOT/form-own-origin.git"
  git -C "$form_store" remote set-url --push origin "$saved_base_origin"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$form_store" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a base pushurl exits 3"
  else
    bad "provenance: a base pushurl exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the pushurl origin match"

  # A file:// URL and the equivalent absolute local path are the same origin.
  local file_store="$workspace/dzmoore/file-url-store"
  make_repo_store "$file_store" file-url
  git -C "$file_store" remote add origin "file://$saved_base_origin"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$file_store" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a file:// origin matches the base absolute path"
  else
    bad "provenance: a file:// origin matches the base absolute path (got $status: $out)"
  fi
  assert_no_store_command "the file/absolute origin match"

  # A second origin URL equal to the base is refused even when the first is
  # the store's own.
  local second_url="$workspace/dzmoore/second-url-store"
  make_repo_store "$second_url" second-url
  git -C "$second_url" remote add origin "$ROOT/second-url-own.git"
  git -C "$second_url" config --add remote.origin.url "$saved_base_origin"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$second_url" \
    "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a second origin URL equal to the base exits 3"
  else
    bad "provenance: a second origin URL equal to the base exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the second-origin-URL refusal"

  # F7: a separate Git repository nested inside the base checkout is refused
  # unless the drafting root is under the base workspace clone root.
  local nested_repo="$BASE/.drafting"
  make_repo_store "$nested_repo" nested-repo
  git -C "$nested_repo" remote add origin "$ROOT/nested-repo-own.git"
  mkdir -p "$ROOT/drafting-outside"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$nested_repo" \
    FAKE_DRAFTING_ROOT="$ROOT/drafting-outside" "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "provenance: a nested repo outside the workspace clone root exits 3"
  else
    bad "provenance: a nested repo outside the workspace clone root exits 3 (got $status: $out)"
  fi
  assert_no_store_command "the nested-repo refusal"

  # The real layout is allowed: the store lives under <base>/repos/<owner>/<repo>
  # and the drafting root is that clone.
  make_nested_store_fixture "$BASE/repos/dzmoore/example-repo"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" "$helper" status
  if [ "$status" -eq 0 ] && grep -q '^argv: list' "$FAKE_BD_LOG" &&
    [ "$(bd_cwd_for list)" = "cwd: $STORE" ]; then
    pass "provenance: the real store under <base>/repos/<owner>/<repo> passes"
  else
    bad "provenance: the real store under <base>/repos/<owner>/<repo> passes (got $status: $out)"
  fi

  # A store outside any Git worktree exits 1.
  local plain="$ROOT/plain-store"
  mkdir -p "$plain/.openspec-store"
  printf 'version: 1\nid: plain\n' >"$plain/.openspec-store/store.yaml"
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$plain" "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "provenance: a store outside any Git worktree exits 1"
  else
    bad "provenance: a store outside any Git worktree exits 1 (got $status: $out)"
  fi
  if printf '%s\n' "$out" | grep -qi 'worktree'; then
    pass "provenance: the no-worktree refusal names the worktree"
  else
    bad "provenance: the no-worktree refusal names the worktree (got '$out')"
  fi
  assert_no_store_command "the no-worktree refusal"

  # A store with no origin is not refused by provenance: status proceeds.
  local no_origin="$workspace/dzmoore/no-origin-store"
  make_repo_store "$no_origin" no-origin
  if ! git -C "$no_origin" remote get-url origin >/dev/null 2>&1; then
    pass "provenance: the no-origin fixture has no origin"
  else
    bad "provenance: the no-origin fixture has no origin"
  fi
  : >"$FAKE_BD_LOG"
  run_prov env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$no_origin" \
    "$helper" status
  if [ "$status" -eq 0 ] && grep -q '^argv: list' "$FAKE_BD_LOG" &&
    [ "$(bd_cwd_for list)" = "cwd: $no_origin" ]; then
    pass "provenance: a store with no origin is not refused"
  else
    bad "provenance: a store with no origin is not refused (got $status: $out)"
  fi
}

# `status`: bd list runs in the store, token and userinfo shapes are replaced on
# stdout and stderr with no other reformatting, the helper writes no file and
# leaves the tracked set unchanged, and a nonzero bd exit becomes helper exit 1.
case_status() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "status: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "status: .devcontainer/bin/beads exists"

  # Distinct secret markers prove the credential is removed, not just moved.
  # The normal lines must survive unchanged on their own stream.
  local stdout_secret='stdout-secret-4a1f'
  local stderr_secret='stderr-secret-9c7d'
  local normal_out='open ledger line: bd-101 ready'
  local normal_err='warning: sync remote is unset'
  local stdout_text="${normal_out}"$'\n'"$(credential_url alice "$stdout_secret" example.invalid private/ledger)"
  local stderr_text="${normal_err}"$'\n'"access_token=${stderr_secret}"

  local out_file="$ROOT/status.out" err_file="$ROOT/status.err"
  local out="" status=0
  run_status() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local base_before store_before base_after store_after
  base_before="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_before="$(git -C "$STORE" status --porcelain --untracked-files=all)"

  : >"$FAKE_BD_LOG"
  run_status env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_LIST_OUT="$stdout_text" FAKE_BD_LIST_ERR="$stderr_text" \
    "$helper" status

  if [ "$status" -eq 0 ]; then
    pass "status: a successful bd list exits 0"
  else
    bad "status: a successful bd list exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if [ "$(bd_cwd_for list)" = "cwd: $STORE" ]; then
    pass "status: bd list runs at the store root"
  else
    bad "status: bd list runs at the store root (got '$(bd_cwd_for list)')"
  fi

  # The normal stdout line survives unchanged and the userinfo credential is
  # replaced while the URL host and path stay readable.
  if grep -qxF -- "$normal_out" "$out_file"; then
    pass "status: a normal stdout line survives"
  else
    bad "status: a normal stdout line survives (got '$out')"
  fi
  if ! grep -qF -- "$stdout_secret" "$out_file"; then
    pass "status: the stdout userinfo credential is removed"
  else
    bad "status: the stdout userinfo credential is removed (got '$out')"
  fi
  if grep -qF -- 'https://[REDACTED]@example.invalid/private/ledger' "$out_file"; then
    pass "status: the stdout credential is replaced and the URL survives"
  else
    bad "status: the stdout credential is replaced and the URL survives (got '$out')"
  fi

  # The normal stderr line survives unchanged and the token shape is replaced.
  if grep -qxF -- "$normal_err" "$err_file"; then
    pass "status: a normal stderr line survives"
  else
    bad "status: a normal stderr line survives (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$stderr_secret" "$err_file"; then
    pass "status: the stderr token credential is removed"
  else
    bad "status: the stderr token credential is removed (got '$(cat "$err_file")')"
  fi
  if grep -qF -- 'access_token=[REDACTED]' "$err_file"; then
    pass "status: the stderr token credential is replaced"
  else
    bad "status: the stderr token credential is replaced (got '$(cat "$err_file")')"
  fi

  # The read is side-effect free from the helper's side: the tracked and
  # untracked state of the base and the store is unchanged and no `.beads`
  # directory appears in either.
  base_after="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_after="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  if [ "$base_after" = "$base_before" ]; then
    pass "status: the base fixture tracked set is unchanged"
  else
    bad "status: the base fixture tracked set is unchanged ($base_after)"
  fi
  if [ "$store_after" = "$store_before" ]; then
    pass "status: the store fixture tracked set is unchanged"
  else
    bad "status: the store fixture tracked set is unchanged ($store_after)"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "status: no .beads directory is created"
  else
    bad "status: no .beads directory is created"
  fi

  # A nonzero bd exit becomes helper exit 1 and its stderr is still redacted.
  local failure
  for failure in 1 3; do
    : >"$FAKE_BD_LOG"
    run_status env PATH="$FAKE_BIN:$PATH" FAKE_BD_LIST_STATUS="$failure" \
      FAKE_BD_LIST_ERR="bd failed (${failure}): token=fail-secret-${failure}" \
      "$helper" status
    if [ "$status" -eq 1 ]; then
      pass "status: bd exit $failure becomes helper exit 1"
    else
      bad "status: bd exit $failure becomes helper exit 1 (got $status)"
    fi
    if ! grep -qF -- "fail-secret-${failure}" "$err_file" &&
      grep -qF -- '[REDACTED]' "$err_file"; then
      pass "status: bd exit $failure stderr is redacted"
    else
      bad "status: bd exit $failure stderr is redacted (got '$(cat "$err_file")')"
    fi
  done
}

# `beads ready` shares the status read path: bd ready runs in the store root,
# stdout and stderr are redacted, the helper writes nothing itself, a bd failure
# becomes exit 1, and an ignored runtime write by bd does not fail the read.
case_ready() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "ready: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "ready: .devcontainer/bin/beads exists"

  # Distinct secret markers prove each credential is removed, not just moved.
  # The normal lines must survive unchanged on their own stream.
  local stdout_secret='ready-secret-5b2e'
  local stderr_secret='ready-token-7d3a'
  local normal_out='ready line: bd-101 unblocked'
  local normal_err='warning: ready remote is unset'
  local stdout_text="${normal_out}"$'\n'"$(credential_url bob "$stdout_secret" example.invalid private/ready)"
  local stderr_text="${normal_err}"$'\n'"api_key=${stderr_secret}"

  local out_file="$ROOT/ready.out" err_file="$ROOT/ready.err"
  local out="" status=0
  run_ready() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local base_before store_before base_after store_after
  base_before="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_before="$(git -C "$STORE" status --porcelain --untracked-files=all)"

  : >"$FAKE_BD_LOG"
  run_ready env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_READY_OUT="$stdout_text" FAKE_BD_READY_ERR="$stderr_text" \
    "$helper" ready

  if [ "$status" -eq 0 ]; then
    pass "ready: a successful bd ready exits 0"
  else
    bad "ready: a successful bd ready exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if [ "$(bd_cwd_for ready)" = "cwd: $STORE" ]; then
    pass "ready: bd ready runs at the store root"
  else
    bad "ready: bd ready runs at the store root (got '$(bd_cwd_for ready)')"
  fi

  # The normal stdout line survives unchanged and the userinfo credential is
  # replaced while the URL host and path stay readable.
  if grep -qxF -- "$normal_out" "$out_file"; then
    pass "ready: a normal stdout line survives"
  else
    bad "ready: a normal stdout line survives (got '$out')"
  fi
  if ! grep -qF -- "$stdout_secret" "$out_file"; then
    pass "ready: the stdout userinfo credential is removed"
  else
    bad "ready: the stdout userinfo credential is removed (got '$out')"
  fi
  if grep -qF -- 'https://[REDACTED]@example.invalid/private/ready' "$out_file"; then
    pass "ready: the stdout credential is replaced and the URL survives"
  else
    bad "ready: the stdout credential is replaced and the URL survives (got '$out')"
  fi

  # The normal stderr line survives unchanged and the token shape is replaced.
  if grep -qxF -- "$normal_err" "$err_file"; then
    pass "ready: a normal stderr line survives"
  else
    bad "ready: a normal stderr line survives (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$stderr_secret" "$err_file"; then
    pass "ready: the stderr token credential is removed"
  else
    bad "ready: the stderr token credential is removed (got '$(cat "$err_file")')"
  fi
  if grep -qF -- 'api_key=[REDACTED]' "$err_file"; then
    pass "ready: the stderr token credential is replaced"
  else
    bad "ready: the stderr token credential is replaced (got '$(cat "$err_file")')"
  fi

  # The read is side-effect free from the helper's side: the tracked and
  # untracked state of the base and the store is unchanged and no `.beads`
  # directory appears in either.
  base_after="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_after="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  if [ "$base_after" = "$base_before" ]; then
    pass "ready: the base fixture tracked set is unchanged"
  else
    bad "ready: the base fixture tracked set is unchanged ($base_after)"
  fi
  if [ "$store_after" = "$store_before" ]; then
    pass "ready: the store fixture tracked set is unchanged"
  else
    bad "ready: the store fixture tracked set is unchanged ($store_after)"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "ready: no .beads directory is created"
  else
    bad "ready: no .beads directory is created"
  fi

  # A nonzero bd exit becomes helper exit 1 and its stderr is still redacted.
  local failure
  for failure in 1 3; do
    : >"$FAKE_BD_LOG"
    run_ready env PATH="$FAKE_BIN:$PATH" FAKE_BD_READY_STATUS="$failure" \
      FAKE_BD_READY_ERR="bd ready failed (${failure}): token=fail-secret-${failure}" \
      "$helper" ready
    if [ "$status" -eq 1 ]; then
      pass "ready: bd exit $failure becomes helper exit 1"
    else
      bad "ready: bd exit $failure becomes helper exit 1 (got $status)"
    fi
    if ! grep -qF -- "fail-secret-${failure}" "$err_file" &&
      grep -qF -- '[REDACTED]' "$err_file"; then
      pass "ready: bd exit $failure stderr is redacted"
    else
      bad "ready: bd exit $failure stderr is redacted (got '$(cat "$err_file")')"
    fi
  done

  # bd may update its own ignored runtime state during a read. The helper must
  # still succeed and create nothing itself: only the ignored file bd wrote
  # appears, and the non-ignored tracked set is unchanged.
  printf '.beads/\n' >"$STORE/.gitignore"
  fixture_commit "$STORE" 'ignore local ledger runtime state'
  store_before="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  : >"$FAKE_BD_LOG"
  run_ready env PATH="$FAKE_BIN:$PATH" FAKE_BD_READY_TOUCH=1 \
    FAKE_BD_READY_OUT='ready line: bd-202 unblocked' "$helper" ready
  if [ "$status" -eq 0 ]; then
    pass "ready: an ignored runtime write during the read still exits 0"
  else
    bad "ready: an ignored runtime write during the read still exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if [ -f "$STORE/.beads/.local_version" ] &&
    git -C "$STORE" check-ignore -q -- .beads/.local_version; then
    pass "ready: bd's ignored runtime file exists and is ignored"
  else
    bad "ready: bd's ignored runtime file exists and is ignored"
  fi
  store_after="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  if [ "$store_after" = "$store_before" ]; then
    pass "ready: the ignored runtime write leaves the non-ignored tracked set unchanged"
  else
    bad "ready: the ignored runtime write leaves the non-ignored tracked set unchanged ($store_after)"
  fi
}

# `beads init` on a clean store: bd init runs with both skip flags and the
# explicit prefix, then bd metrics off, both in the store root. The helper
# creates the four files and the database directory, accepts bd's tracked set,
# leaves hooks and the base untouched, and prints the store root and commit id.
case_init() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "init: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "init: .devcontainer/bin/beads exists"

  local out_file="$ROOT/init.out" err_file="$ROOT/init.err"
  local out="" status=0
  run_init() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local before_head hooks_before hooks_status_before
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  hooks_before="$(git -C "$STORE" config --get core.hooksPath)"
  hooks_status_before="$(git -C "$STORE" status --porcelain --untracked-files=all -- .githooks)"

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init --prefix devbase

  if [ "$status" -eq 0 ]; then
    pass "init: a clean store with a prefix exits 0"
  else
    bad "init: a clean store with a prefix exits 0 (got $status: $out $(cat "$err_file"))"
  fi

  local new_head
  new_head="$(git -C "$STORE" rev-parse --verify HEAD)"
  if [ "$out" = "${STORE}"$'\n'"${new_head}" ]; then
    pass "init: stdout is the store root and the commit id"
  else
    bad "init: stdout is the store root and the commit id (got '$out')"
  fi

  local init_argv='init --skip-agents --skip-hooks --prefix devbase'
  if grep -qxF "argv: $init_argv" "$FAKE_BD_LOG"; then
    pass "init: bd init runs with both skip flags and the prefix"
  else
    bad "init: bd init runs with both skip flags and the prefix (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for "$init_argv")" = "cwd: $STORE" ]; then
    pass "init: bd init runs at the store root"
  else
    bad "init: bd init runs at the store root (got '$(bd_cwd_for "$init_argv")')"
  fi
  if grep -qxF 'argv: metrics off' "$FAKE_BD_LOG"; then
    pass "init: bd metrics off runs"
  else
    bad "init: bd metrics off runs"
  fi
  if [ "$(bd_cwd_for 'metrics off')" = "cwd: $STORE" ]; then
    pass "init: bd metrics off runs at the store root"
  else
    bad "init: bd metrics off runs at the store root (got '$(bd_cwd_for 'metrics off')')"
  fi

  local init_line metrics_line
  init_line="$(grep -n '^argv: init ' "$FAKE_BD_LOG" | head -n1 | cut -d: -f1 || true)"
  metrics_line="$(grep -n '^argv: metrics off$' "$FAKE_BD_LOG" | head -n1 | cut -d: -f1 || true)"
  if [ -n "$init_line" ] && [ -n "$metrics_line" ] && [ "$init_line" -lt "$metrics_line" ]; then
    pass "init: bd metrics off runs after bd init"
  else
    bad "init: bd metrics off runs after bd init (init line '$init_line', metrics line '$metrics_line')"
  fi

  local path
  for path in .beads/config.yaml .beads/metadata.json .beads/.gitignore .beads/README.md; do
    if [ -f "$STORE/$path" ]; then
      pass "init: creates $path"
    else
      bad "init: creates $path"
    fi
  done
  if [ -d "$STORE/.beads/embeddeddolt" ]; then
    pass "init: creates the ignored .beads/embeddeddolt directory"
  else
    bad "init: creates the ignored .beads/embeddeddolt directory"
  fi

  local tracked
  tracked="$(git -C "$STORE" ls-files -- .beads)"
  for path in .beads/config.yaml .beads/metadata.json .beads/.gitignore; do
    if printf '%s\n' "$tracked" | grep -qxF -- "$path"; then
      pass "init: tracks $path"
    else
      bad "init: tracks $path (tracked '$tracked')"
    fi
  done
  if ! printf '%s\n' "$tracked" | grep -q '^\.beads/hooks/'; then
    pass "init: tracks no .beads/hooks path"
  else
    bad "init: tracks no .beads/hooks path (tracked '$tracked')"
  fi
  if ! printf '%s\n' "$tracked" |
    grep -Eq '^\.beads/(embeddeddolt|dolt|proxieddb)(/|$)'; then
    pass "init: tracks no database path"
  else
    bad "init: tracks no database path (tracked '$tracked')"
  fi
  if [ "$(git -C "$STORE" config --get core.hooksPath)" = "$hooks_before" ] &&
    [ "$(git -C "$STORE" status --porcelain --untracked-files=all -- .githooks)" = "$hooks_status_before" ]; then
    pass "init: leaves core.hooksPath and the hooks directory unchanged"
  else
    bad "init: leaves core.hooksPath and the hooks directory unchanged"
  fi
  if [ ! -e "$BASE/.beads" ]; then
    pass "init: creates no .beads directory in the base"
  else
    bad "init: creates no .beads directory in the base"
  fi

  # Scenario 2: the real store shape. The store is the `stores/<id>`
  # subdirectory of a separate drafting repository, so Git reports bd's commit
  # paths relative to that repository's top level, above the store root.
  make_nested_store_fixture
  if [ "$(git -C "$STORE" rev-parse --show-prefix)" = "stores/$FAKE_STORE_ID/" ] &&
    [ "$(git -C "$STORE" rev-parse --show-toplevel)" = "$ROOT/drafting-repo" ]; then
    pass "init: the nested fixture puts the store below its Git top level"
  else
    bad "init: the nested fixture puts the store below its Git top level"
  fi

  local nested_before nested_after nested_hooks_before
  nested_before="$(git -C "$STORE" rev-parse HEAD)"
  nested_hooks_before="$(git -C "$STORE" config --get core.hooksPath)"

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init --prefix devbase

  if [ "$status" -eq 0 ]; then
    pass "init: a nested store exits 0"
  else
    bad "init: a nested store exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  nested_after="$(git -C "$STORE" rev-parse --verify HEAD)"
  if [ "$nested_after" != "$nested_before" ] &&
    [ "$out" = "${STORE}"$'\n'"${nested_after}" ]; then
    pass "init: a nested store prints the store root and the commit id"
  else
    bad "init: a nested store prints the store root and the commit id (got '$out')"
  fi
  if [ "$(bd_cwd_for "$init_argv")" = "cwd: $STORE" ]; then
    pass "init: bd init runs at the nested store root"
  else
    bad "init: bd init runs at the nested store root (got '$(bd_cwd_for "$init_argv")')"
  fi
  for path in .beads/config.yaml .beads/metadata.json .beads/.gitignore .beads/README.md; do
    if [ -f "$STORE/$path" ]; then
      pass "init: the nested store creates $path"
    else
      bad "init: the nested store creates $path"
    fi
  done
  if [ "$(git -C "$STORE" config --get core.hooksPath)" = "$nested_hooks_before" ] &&
    [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all -- .githooks)" ]; then
    pass "init: the nested store leaves core.hooksPath and the hooks directory unchanged"
  else
    bad "init: the nested store leaves core.hooksPath and the hooks directory unchanged"
  fi
  if [ ! -e "$BASE/.beads" ]; then
    pass "init: a nested store creates no .beads directory in the base"
  else
    bad "init: a nested store creates no .beads directory in the base"
  fi

  # Scenario 3: bd init and bd metrics off write a synthetic credential to
  # stderr. The helper must redact both streams, not discard or inherit them.
  local gh_prefix='ghp'"_"
  local init_err_secret="${gh_prefix}$(printf 'e%.0s' $(seq 1 24))"
  local metrics_err_secret="${gh_prefix}$(printf 'f%.0s' $(seq 1 24))"
  make_store_fixture "$ROOT/store-init-stderr"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_ERR="$init_err_secret" \
    FAKE_BD_METRICS_ERR="$metrics_err_secret" "$helper" init

  if [ "$status" -eq 0 ]; then
    pass "init: credential-bearing bd stderr exits 0"
  else
    bad "init: credential-bearing bd stderr exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qF -- "$init_err_secret" "$err_file" &&
    ! grep -qF -- "$metrics_err_secret" "$err_file"; then
    pass "init: redacts the bd init and bd metrics off stderr"
  else
    bad "init: redacts the bd init and bd metrics off stderr (got '$(cat "$err_file")')"
  fi
  if [ "$(grep -cF -- '[REDACTED TOKEN]' "$err_file")" -ge 2 ]; then
    pass "init: both bd stderr credentials are replaced"
  else
    bad "init: both bd stderr credentials are replaced (got '$(cat "$err_file")')"
  fi

  # Clean control: ordinary bd stderr survives the redaction unchanged.
  make_store_fixture "$ROOT/store-init-stderr-clean"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_ERR='normal init stderr' \
    FAKE_BD_METRICS_ERR='normal metrics stderr' "$helper" init
  if [ "$status" -eq 0 ] &&
    grep -qxF -- 'normal init stderr' "$err_file" &&
    grep -qxF -- 'normal metrics stderr' "$err_file"; then
    pass "init: preserves ordinary bd stderr"
  else
    bad "init: preserves ordinary bd stderr (got $status: '$(cat "$err_file")')"
  fi
}

# `beads init` accepts bd's single auto-commit, whose paths are all under
# `.beads/` or the store-root `.gitignore`, without rewriting it. A future bd
# that stages but does not commit leaves HEAD alone; the helper stages the
# expected files, reports that no commit was made, and still verifies the set.
case_init_commit() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "init-commit: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "init-commit: .devcontainer/bin/beads exists"

  local out_file="$ROOT/init-commit.out" err_file="$ROOT/init-commit.err"
  local out="" status=0
  run_init() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  # Scenario 1: bd 1.3.4 auto-commits its initialization.
  local before_head before_reflog after_reflog new_head
  local count="" parent="" paths="" message="" path tracked unexpected=""
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init

  if [ "$status" -eq 0 ]; then
    pass "init-commit: bd's auto-commit init exits 0"
  else
    bad "init-commit: bd's auto-commit init exits 0 (got $status: $out $(cat "$err_file"))"
  fi

  if grep -qxF 'argv: init --skip-agents --skip-hooks' "$FAKE_BD_LOG" &&
    ! grep -q -- '^argv: init .*--prefix' "$FAKE_BD_LOG"; then
    pass "init-commit: bd init runs without a prefix flag when none is given"
  else
    bad "init-commit: bd init runs without a prefix flag when none is given"
  fi

  new_head="$(git -C "$STORE" rev-parse --verify HEAD)"
  count="$(git -C "$STORE" rev-list --count "$before_head..$new_head" 2>/dev/null || true)"
  parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
  if [ "$new_head" != "$before_head" ] && [ "$count" = "1" ] && [ "$parent" = "$before_head" ]; then
    pass "init-commit: HEAD advances by exactly one commit whose parent is the old HEAD"
  else
    bad "init-commit: HEAD advances by exactly one commit whose parent is the old HEAD (count '$count', parent '$parent')"
  fi

  paths="$(git -C "$STORE" diff-tree --no-commit-id --name-only -r "$new_head" 2>/dev/null || true)"
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      .beads/* | .gitignore) ;;
      *) unexpected="$path" ;;
    esac
  done <<<"$paths"
  if [ -z "$unexpected" ] && printf '%s\n' "$paths" | grep -qxF -- '.gitignore'; then
    pass "init-commit: every commit path is under .beads/ or the store-root .gitignore"
  else
    bad "init-commit: every commit path is under .beads/ or the store-root .gitignore (paths '$(printf '%s' "$paths" | tr '\n' ' ')', unexpected '$unexpected')"
  fi

  message="$(git -C "$STORE" log -1 --format=%s 2>/dev/null || true)"
  if [ "$message" = 'bd init: initialize beads issue tracking' ]; then
    pass "init-commit: the bd commit keeps its message"
  else
    bad "init-commit: the bd commit keeps its message (got '$message')"
  fi

  # The helper must not reset or amend: exactly one new HEAD reflog entry, and
  # no reset or amend entry at all.
  after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  local before_count after_count
  before_count="$(printf '%s\n' "$before_reflog" | awk 'NF { n++ } END { print n + 0 }')"
  after_count="$(printf '%s\n' "$after_reflog" | awk 'NF { n++ } END { print n + 0 }')"
  if [ "$after_count" -eq $((before_count + 1)) ]; then
    pass "init-commit: the helper adds exactly one reflog entry"
  else
    bad "init-commit: the helper adds exactly one reflog entry (before $before_count, after $after_count)"
  fi
  if ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
    pass "init-commit: the helper never amends or resets"
  else
    bad "init-commit: the helper never amends or resets"
  fi

  tracked="$(git -C "$STORE" ls-files -- .beads)"
  for path in .beads/config.yaml .beads/metadata.json .beads/.gitignore; do
    if printf '%s\n' "$tracked" | grep -qxF -- "$path"; then
      pass "init-commit: the tracked set includes $path"
    else
      bad "init-commit: the tracked set includes $path (tracked '$tracked')"
    fi
  done
  if printf '%s\n' "$tracked" | grep -qxF -- '.beads/README.md'; then
    pass "init-commit: the tracked README.md is allowed"
  else
    bad "init-commit: the tracked README.md is allowed (tracked '$tracked')"
  fi
  if ! printf '%s\n' "$tracked" | grep -q '^\.beads/hooks/'; then
    pass "init-commit: no hooks path is tracked"
  else
    bad "init-commit: no hooks path is tracked (tracked '$tracked')"
  fi
  if ! printf '%s\n' "$tracked" |
    grep -Eq '^\.beads/(embeddeddolt|dolt|proxieddb)(/|$)'; then
    pass "init-commit: no database path is tracked"
  else
    bad "init-commit: no database path is tracked (tracked '$tracked')"
  fi
  if [ "$(git -C "$STORE" config --get core.hooksPath)" = ".githooks" ] &&
    [ -z "$(git -C "$STORE" status --porcelain --untracked-files=all -- .githooks)" ]; then
    pass "init-commit: core.hooksPath and the hooks directory are unchanged"
  else
    bad "init-commit: core.hooksPath and the hooks directory are unchanged"
  fi

  # Scenario 2: a future bd creates and stages the files but does not commit.
  make_store_fixture "$ROOT/store-nocommit"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_NO_COMMIT=1 "$helper" init

  if [ "$status" -eq 0 ]; then
    pass "init-commit: a bd that stages without committing exits 0"
  else
    bad "init-commit: a bd that stages without committing exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if [ "$out" = "$STORE" ]; then
    pass "init-commit: no commit id is printed when HEAD does not move"
  else
    bad "init-commit: no commit id is printed when HEAD does not move (got '$out')"
  fi
  if grep -qi 'no commit' "$err_file"; then
    pass "init-commit: the helper reports that no commit was made"
  else
    bad "init-commit: the helper reports that no commit was made (got '$(cat "$err_file")')"
  fi

  new_head="$(git -C "$STORE" rev-parse --verify HEAD)"
  after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  if [ "$new_head" = "$before_head" ] && [ "$after_reflog" = "$before_reflog" ]; then
    pass "init-commit: HEAD and the reflog are unchanged when bd does not commit"
  else
    bad "init-commit: HEAD and the reflog are unchanged when bd does not commit"
  fi
  if ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
    pass "init-commit: no commit is amended or reset in the no-commit case"
  else
    bad "init-commit: no commit is amended or reset in the no-commit case"
  fi

  local staged
  staged="$(git -C "$STORE" diff --cached --name-only -- .beads)"
  for path in .beads/config.yaml .beads/metadata.json .beads/.gitignore .beads/README.md; do
    if [ -f "$STORE/$path" ] && printf '%s\n' "$staged" | grep -qxF -- "$path"; then
      pass "init-commit: the no-commit case stages $path"
    else
      bad "init-commit: the no-commit case stages $path (staged '$(printf '%s' "$staged" | tr '\n' ' ')')"
    fi
  done
  if [ -d "$STORE/.beads/embeddeddolt" ]; then
    pass "init-commit: the no-commit case creates the database directory"
  else
    bad "init-commit: the no-commit case creates the database directory"
  fi
  tracked="$(git -C "$STORE" ls-files -- .beads)"
  if ! printf '%s\n' "$tracked" |
    grep -Eq '^\.beads/(hooks|embeddeddolt|dolt|proxieddb)(/|$)'; then
    pass "init-commit: the no-commit tracked set has no hooks or database path"
  else
    bad "init-commit: the no-commit tracked set has no hooks or database path (tracked '$tracked')"
  fi

  # Scenario 3: the real store shape. The store lives at `stores/<id>` inside a
  # separate drafting repository, so Git reports the commit paths relative to
  # the repository top level and the helper must still accept them.
  make_nested_store_fixture
  before_head="$(git -C "$STORE" rev-parse HEAD)"

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init

  if [ "$status" -eq 0 ]; then
    pass "init-commit: a nested store accepts bd's single commit"
  else
    bad "init-commit: a nested store accepts bd's single commit (got $status: $out $(cat "$err_file"))"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD)"
  paths="$(git -C "$STORE" diff-tree --no-commit-id --name-only -r "$new_head" 2>/dev/null || true)"
  if printf '%s\n' "$paths" | grep -qxF -- "stores/$FAKE_STORE_ID/.gitignore" &&
    printf '%s\n' "$paths" | grep -q "^stores/$FAKE_STORE_ID/\.beads/"; then
    pass "init-commit: the nested commit is reported above the store root"
  else
    bad "init-commit: the nested commit is reported above the store root (paths '$(printf '%s' "$paths" | tr '\n' ' ')')"
  fi

  # Scenario 4: an unexpected path in a nested store commit is refused, and the
  # refusal names that path rather than a valid nested ledger path.
  make_nested_store_fixture "$ROOT/drafting-repo-unexpected"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_EXTRA_PATH=unexpected.txt \
    "$helper" init

  if [ "$status" -eq 1 ]; then
    pass "init-commit: a nested commit with an unexpected path exits 1"
  else
    bad "init-commit: a nested commit with an unexpected path exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF "contains unexpected path 'stores/$FAKE_STORE_ID/unexpected.txt'" "$err_file"; then
    pass "init-commit: the nested refusal names the unexpected path"
  else
    bad "init-commit: the nested refusal names the unexpected path (got '$(cat "$err_file")')"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  if [ -n "$new_head" ] &&
    [ "$(git -C "$STORE" rev-list --count "$before_head..$new_head")" = "1" ] &&
    [ "$(git -C "$STORE" rev-parse --verify "$new_head^")" = "$before_head" ]; then
    pass "init-commit: the rejected nested commit is left in place"
  else
    bad "init-commit: the rejected nested commit is left in place"
  fi

  # Scenario 4b: a `.beads` path outside the four accepted files is refused even
  # though it is under `.beads/`.
  make_store_fixture "$ROOT/store-extra-beads"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_EXTRA_PATH=.beads/extra \
    "$helper" init

  if [ "$status" -eq 1 ]; then
    pass "init-commit: an extra .beads path in the commit exits 1"
  else
    bad "init-commit: an extra .beads path in the commit exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF "contains unexpected path '.beads/extra'" "$err_file"; then
    pass "init-commit: the extra .beads path refusal names the path"
  else
    bad "init-commit: the extra .beads path refusal names the path (got '$(cat "$err_file")')"
  fi

  # Scenario 5: bd's commit is the repository's root commit. Without `--root`
  # diff-tree reports no paths and the check would accept anything.
  make_root_commit_store_fixture "$ROOT/store-root-unexpected"
  if ! git -C "$STORE" rev-parse --verify HEAD >/dev/null 2>&1; then
    pass "init-commit: the root-commit fixture starts with an unborn HEAD"
  else
    bad "init-commit: the root-commit fixture starts with an unborn HEAD"
  fi

  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_EXTRA_PATH=unexpected.txt \
    "$helper" init

  if [ "$status" -eq 1 ]; then
    pass "init-commit: a root commit with an unexpected path exits 1"
  else
    bad "init-commit: a root commit with an unexpected path exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF "contains unexpected path 'unexpected.txt'" "$err_file"; then
    pass "init-commit: the root-commit refusal names the unexpected path"
  else
    bad "init-commit: the root-commit refusal names the unexpected path (got '$(cat "$err_file")')"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
  if [ -n "$new_head" ] && [ -z "$parent" ]; then
    pass "init-commit: the rejected root commit is left in place"
  else
    bad "init-commit: the rejected root commit is left in place"
  fi

  # A root commit whose paths are all in the accepted set is still accepted.
  make_root_commit_store_fixture "$ROOT/store-root-clean"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init

  if [ "$status" -eq 0 ]; then
    pass "init-commit: a clean root commit is accepted"
  else
    bad "init-commit: a clean root commit is accepted (got $status: $out $(cat "$err_file"))"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  paths="$(git -C "$STORE" diff-tree --root --no-commit-id --name-only -r "$new_head" 2>/dev/null || true)"
  if [ -n "$new_head" ] &&
    printf '%s\n' "$paths" | grep -qxF -- '.gitignore' &&
    printf '%s\n' "$paths" | grep -q '^\.beads/'; then
    pass "init-commit: the accepted root commit carries the ledger paths"
  else
    bad "init-commit: the accepted root commit carries the ledger paths (paths '$(printf '%s' "$paths" | tr '\n' ' ')')"
  fi
}

# `beads init` refuses unsafe state before any bd store command and fails closed
# after a partial run: a pre-existing ledger, a dirty index, a store outside a
# Git worktree, a credential-bearing origin, an unignored database, a credential
# in a committed ledger file, a changed hook, and a failing metrics command. A
# post-init failure reports the initialized ledger and never resets or amends.
case_init_failures() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "init-failures: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "init-failures: .devcontainer/bin/beads exists"

  local out_file="$ROOT/init-failures.out" err_file="$ROOT/init-failures.err"
  local out="" status=0
  run_init() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local before_head before_reflog after_reflog
  local new_head count parent

  # Scenario 1: `.beads/` already exists. The helper refuses with exit 1 before
  # any bd store command and leaves the existing directory and HEAD alone.
  make_store_fixture "$ROOT/store-existing"
  mkdir -p "$STORE/.beads"
  printf 'preexisting\n' >"$STORE/.beads/keep"
  if git -C "$STORE" diff --cached --quiet --; then
    pass "init-failures: the pre-existing-ledger fixture has a clean index"
  else
    bad "init-failures: the pre-existing-ledger fixture has a clean index"
  fi
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a pre-existing .beads/ exits 1"
  else
    bad "init-failures: a pre-existing .beads/ exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qE '^argv: (init|metrics)( |$)' "$FAKE_BD_LOG"; then
    pass "init-failures: a pre-existing .beads/ runs no bd store command"
  else
    bad "init-failures: a pre-existing .beads/ runs no bd store command (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if grep -qi 'already exists' "$err_file"; then
    pass "init-failures: the existing-ledger refusal names the existing .beads directory"
  else
    bad "init-failures: the existing-ledger refusal names the existing .beads directory (got '$(cat "$err_file")')"
  fi
  if [ -f "$STORE/.beads/keep" ] &&
    [ "$(git -C "$STORE" rev-parse HEAD)" = "$before_head" ] &&
    [ "$(git -C "$STORE" reflog --format='%H %gs')" = "$before_reflog" ]; then
    pass "init-failures: the existing-ledger refusal leaves the directory and HEAD in place"
  else
    bad "init-failures: the existing-ledger refusal leaves the directory and HEAD in place"
  fi

  # Scenario 2: a dirty index. bd init commits the whole index, so the helper
  # must refuse before bd runs and must not reset the staged change.
  make_store_fixture "$ROOT/store-dirty"
  printf 'staged\n' >"$STORE/staged.txt"
  git -C "$STORE" add -- staged.txt
  if ! git -C "$STORE" diff --cached --quiet --; then
    pass "init-failures: the dirty-index fixture has a staged change"
  else
    bad "init-failures: the dirty-index fixture has a staged change"
  fi
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a dirty index exits 1"
  else
    bad "init-failures: a dirty index exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qE '^argv: (init|metrics)( |$)' "$FAKE_BD_LOG"; then
    pass "init-failures: a dirty index exits 1 before bd"
  else
    bad "init-failures: a dirty index exits 1 before bd (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if grep -qi 'index' "$err_file" && grep -qi 'staged' "$err_file"; then
    pass "init-failures: the dirty-index refusal names the staged index"
  else
    bad "init-failures: the dirty-index refusal names the staged index (got '$(cat "$err_file")')"
  fi
  if printf '%s\n' "$(git -C "$STORE" diff --cached --name-only)" |
    grep -qxF -- 'staged.txt' &&
    [ "$(git -C "$STORE" rev-parse HEAD)" = "$before_head" ] &&
    [ "$(git -C "$STORE" reflog --format='%H %gs')" = "$before_reflog" ]; then
    pass "init-failures: the dirty-index refusal leaves the staged change and HEAD in place"
  else
    bad "init-failures: the dirty-index refusal leaves the staged change and HEAD in place"
  fi

  # Scenario 3: the store is not inside a Git worktree. The helper exits 1 and
  # runs no bd store command.
  make_store_fixture "$ROOT/store-noworktree"
  mv -- "$STORE/.git" "$STORE/.git-detached"
  if ! git -C "$STORE" rev-parse --show-toplevel >/dev/null 2>&1; then
    pass "init-failures: the no-worktree fixture has no Git worktree"
  else
    bad "init-failures: the no-worktree fixture has no Git worktree"
  fi
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a store outside a Git worktree exits 1"
  else
    bad "init-failures: a store outside a Git worktree exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qE '^argv: (init|metrics)( |$)' "$FAKE_BD_LOG"; then
    pass "init-failures: a store outside a Git worktree runs no bd store command"
  else
    bad "init-failures: a store outside a Git worktree runs no bd store command (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if grep -qi 'worktree' "$err_file"; then
    pass "init-failures: the no-worktree refusal names the worktree"
  else
    bad "init-failures: the no-worktree refusal names the worktree (got '$(cat "$err_file")')"
  fi

  # Scenario 4: a credential-bearing origin. The helper exits 3 before bd and
  # does not echo the credential.
  make_store_fixture "$ROOT/store-credential-origin"
  git -C "$STORE" remote set-url origin \
    "$(credential_url user secret-token example.invalid store.git)"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 3 ]; then
    pass "init-failures: a credential-bearing origin exits 3"
  else
    bad "init-failures: a credential-bearing origin exits 3 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qE '^argv: (init|metrics)( |$)' "$FAKE_BD_LOG"; then
    pass "init-failures: a credential-bearing origin exits 3 before bd"
  else
    bad "init-failures: a credential-bearing origin exits 3 before bd (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if grep -qi 'credential' "$err_file"; then
    pass "init-failures: the credential-origin refusal says the origin carries a credential"
  else
    bad "init-failures: the credential-origin refusal says the origin carries a credential (got '$(cat "$err_file")')"
  fi
  if ! grep -qF 'secret-token' "$err_file" &&
    [ "$(git -C "$STORE" rev-parse HEAD)" = "$before_head" ]; then
    pass "init-failures: the credential-origin refusal does not echo the credential and leaves HEAD in place"
  else
    bad "init-failures: the credential-origin refusal does not echo the credential and leaves HEAD in place"
  fi

  # Scenario 5: each database directory is unignored after init. The helper
  # exits 1, names the path, and leaves bd's commit in place without rewriting
  # it. `git check-ignore` proves the fixture really is unignored.
  local db
  for db in embeddeddolt dolt proxieddb; do
    make_store_fixture "$ROOT/store-unignored-$db"
    before_head="$(git -C "$STORE" rev-parse HEAD)"
    before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
    : >"$FAKE_BD_LOG"
    run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_UNIGNORED_DB="$db" \
      "$helper" init
    if [ "$status" -eq 1 ]; then
      pass "init-failures: an unignored .beads/$db exits 1"
    else
      bad "init-failures: an unignored .beads/$db exits 1 (got $status: $out $(cat "$err_file"))"
    fi
    if ! git -C "$STORE" check-ignore -q -- ".beads/$db/"; then
      pass "init-failures: the unignored-$db fixture is not matched by git check-ignore"
    else
      bad "init-failures: the unignored-$db fixture is not matched by git check-ignore"
    fi
    if grep -qF ".beads/$db/" "$err_file" && grep -qi 'unignored' "$err_file"; then
      pass "init-failures: the unignored .beads/$db refusal names the unignored path"
    else
      bad "init-failures: the unignored .beads/$db refusal names the unignored path (got '$(cat "$err_file")')"
    fi
    new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
    count="$(git -C "$STORE" rev-list --count "$before_head..$new_head" 2>/dev/null || true)"
    parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
    after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
    if [ -n "$new_head" ] && [ "$count" = "1" ] && [ "$parent" = "$before_head" ] &&
      ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
      pass "init-failures: the unignored .beads/$db refusal leaves bd's commit in place with no rewrite"
    else
      bad "init-failures: the unignored .beads/$db refusal leaves bd's commit in place with no rewrite"
    fi
  done

  # Scenario 6: a credential shape in a committed `.beads` file while the
  # working-tree copy is clean. The helper must inspect the commit, exit 1, name
  # the file, and not rewrite the commit that carries the credential. Generate
  # the synthetic credential at runtime so no literal token lives in the suite.
  make_store_fixture "$ROOT/store-credential-config"
  local credential
  credential="$(credential_url user "smoke-$$-${RANDOM}-secret" example.invalid db)"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_INIT_CREDENTIAL="$credential" \
    FAKE_BD_INIT_CREDENTIAL_CLEAN_TREE=1 \
    "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a credential in a committed .beads file exits 1"
  else
    bad "init-failures: a credential in a committed .beads file exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF '.beads/config.yaml' "$err_file" && grep -qi 'credential' "$err_file"; then
    pass "init-failures: the committed-credential refusal names the file"
  else
    bad "init-failures: the committed-credential refusal names the file (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$credential" "$err_file"; then
    pass "init-failures: the committed-credential refusal does not echo the credential"
  else
    bad "init-failures: the committed-credential refusal does not echo the credential"
  fi
  if ! grep -qF -- "$credential" "$STORE/.beads/config.yaml"; then
    pass "init-failures: the credential fixture leaves the working tree clean"
  else
    bad "init-failures: the credential fixture leaves the working tree clean"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  count="$(git -C "$STORE" rev-list --count "$before_head..$new_head" 2>/dev/null || true)"
  parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
  after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  if [ -n "$new_head" ] && [ "$count" = "1" ] && [ "$parent" = "$before_head" ] &&
    git -C "$STORE" show "$new_head:.beads/config.yaml" 2>/dev/null |
    grep -qF -- "$credential" &&
    ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
    pass "init-failures: the committed-credential refusal leaves the credential-bearing commit unrewritten"
  else
    bad "init-failures: the committed-credential refusal leaves the credential-bearing commit unrewritten"
  fi

  # Control: a clean committed ledger still exits 0, so the committed-blob scan
  # does not reject a credential-free commit.
  make_store_fixture "$ROOT/store-clean-commit"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 0 ]; then
    pass "init-failures: a clean committed ledger exits 0"
  else
    bad "init-failures: a clean committed ledger exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qi 'credential' "$err_file"; then
    pass "init-failures: the clean-commit control reports no credential"
  else
    bad "init-failures: the clean-commit control reports no credential (got '$(cat "$err_file")')"
  fi

  # Scenario 6b: a credential in the committed store-root .gitignore, which the
  # helper must scan in addition to the .beads files.
  make_store_fixture "$ROOT/store-credential-gitignore"
  local gitignore_credential="token=token-secret-$$-${RANDOM}"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_INIT_GITIGNORE_CREDENTIAL="$gitignore_credential" \
    "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a credential in the committed root .gitignore exits 1"
  else
    bad "init-failures: a credential in the committed root .gitignore exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF '.gitignore' "$err_file" && grep -qi 'credential' "$err_file"; then
    pass "init-failures: the root-.gitignore credential refusal names the file"
  else
    bad "init-failures: the root-.gitignore credential refusal names the file (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$gitignore_credential" "$err_file"; then
    pass "init-failures: the root-.gitignore refusal does not echo the credential"
  else
    bad "init-failures: the root-.gitignore refusal does not echo the credential"
  fi

  # Scenario 6c: every detector shape in a committed .beads/config.yaml is
  # refused. The values are assembled at runtime so the tracked suite carries no
  # literal token, key, or credential URL. Shape values are never printed.
  local begin end auth_word gh_token gh_pat gl_pat cloud_key cloud_key2
  local cloud_key3 pem pgp shape index=0
  begin="$(printf -- '-----BEGIN')"
  end="$(printf -- '-----END')"
  auth_word="Authorization"
  gh_token="ghp_$(printf 'a%.0s' $(seq 1 24))"
  gh_pat="github_pat_$(printf 'b%.0s' $(seq 1 24))"
  gl_pat="glpat-$(printf 'c%.0s' $(seq 1 22))"
  cloud_key="AKIA$(printf 'D%.0s' $(seq 1 16))"
  cloud_key2="ASIA$(printf 'E%.0s' $(seq 1 16))"
  cloud_key3="AIza$(printf 'F%.0s' $(seq 1 35))"
  pem="$begin RSA PRIVATE KEY-----$'\n'body-$RANDOM$'\n'$end RSA PRIVATE KEY-----"
  pgp="$begin PGP PRIVATE KEY BLOCK-----$'\n'body-$RANDOM$'\n'$end PGP PRIVATE KEY BLOCK-----"
  local -a credential_shapes=(
    "$(credential_url user "$(printf 'url-secret')" example.invalid repo.git)"
    "user:$(printf 'scp-secret')@example.invalid:owner/repo.git"
    "$auth_word: Bearer $(printf 'auth-secret')"
    "Bearer $(printf 'bearer-secret')"
    "$pem"
    "$pgp"
    "$gh_token"
    "$gh_pat"
    "$gl_pat"
    "$cloud_key"
    "$cloud_key2"
    "$cloud_key3"
    "token=$(printf 'token-secret')"
    "password=$(printf 'password-secret')"
  )
  for shape in "${credential_shapes[@]}"; do
    index=$((index + 1))
    make_store_fixture "$ROOT/store-credential-shape-$index"
    : >"$FAKE_BD_LOG"
    run_init env PATH="$FAKE_BIN:$PATH" \
      FAKE_BD_INIT_CREDENTIAL="$shape" "$helper" init
    if [ "$status" -eq 1 ]; then
      pass "init-failures: committed credential shape $index exits 1"
    else
      bad "init-failures: committed credential shape $index exits 1 (got $status: $out $(cat "$err_file"))"
    fi
    if ! grep -qi 'credential' "$err_file"; then
      bad "init-failures: committed credential shape $index is reported as a credential"
    else
      pass "init-failures: committed credential shape $index is reported as a credential"
    fi
  done

  # F5: a refusal never echoes the absolute store path or its origin.
  make_store_fixture "$ROOT/store-refusal-redaction"
  local redaction_origin
  redaction_origin="$(git -C "$STORE" remote get-url origin)"
  printf 'staged\n' >"$STORE/staged-redaction.txt"
  git -C "$STORE" add -- staged-redaction.txt
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: the redaction-control refusal exits 1"
  else
    bad "init-failures: the redaction-control refusal exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if ! grep -qF -- "$STORE" "$err_file" &&
    ! grep -qF -- "$redaction_origin" "$err_file"; then
    pass "init-failures: a refusal does not echo the absolute store path or origin"
  else
    bad "init-failures: a refusal does not echo the absolute store path or origin (got '$(cat "$err_file")')"
  fi

  # Scenario 7: bd changes core.hooksPath during init. The helper exits 1,
  # reports the initialized ledger and the changed hook value, and does not
  # reset or amend bd's commit.
  make_store_fixture "$ROOT/store-hook-change"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_INIT_HOOK_CHANGE='.changed-hooks' \
    "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a changed hook exits 1"
  else
    bad "init-failures: a changed hook exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'initialized the ledger' "$err_file"; then
    pass "init-failures: the changed-hook refusal reports the initialized ledger"
  else
    bad "init-failures: the changed-hook refusal reports the initialized ledger (got '$(cat "$err_file")')"
  fi
  if grep -qF '.changed-hooks' "$err_file"; then
    pass "init-failures: the changed-hook refusal reports the changed hook value"
  else
    bad "init-failures: the changed-hook refusal reports the changed hook value (got '$(cat "$err_file")')"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  count="$(git -C "$STORE" rev-list --count "$before_head..$new_head" 2>/dev/null || true)"
  parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
  after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  if [ -n "$new_head" ] && [ "$count" = "1" ] && [ "$parent" = "$before_head" ] &&
    [ "$(git -C "$STORE" config --get core.hooksPath)" = '.changed-hooks' ] &&
    ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
    pass "init-failures: the changed-hook refusal leaves bd's commit and the changed hook with no rewrite"
  else
    bad "init-failures: the changed-hook refusal leaves bd's commit and the changed hook with no rewrite"
  fi

  # Scenario 8: bd metrics off fails after bd init committed the ledger. The
  # helper exits 1, reports the initialized ledger and that metrics may remain
  # enabled, and leaves bd's commit in place.
  make_store_fixture "$ROOT/store-metrics-failure"
  before_head="$(git -C "$STORE" rev-parse HEAD)"
  before_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  : >"$FAKE_BD_LOG"
  run_init env PATH="$FAKE_BIN:$PATH" FAKE_BD_METRICS_STATUS=1 "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "init-failures: a failing bd metrics off exits 1"
  else
    bad "init-failures: a failing bd metrics off exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'initialized' "$err_file"; then
    pass "init-failures: the metrics failure reports the initialized ledger"
  else
    bad "init-failures: the metrics failure reports the initialized ledger (got '$(cat "$err_file")')"
  fi
  if grep -qi 'metrics may remain enabled' "$err_file"; then
    pass "init-failures: the metrics failure says metrics may remain enabled"
  else
    bad "init-failures: the metrics failure says metrics may remain enabled (got '$(cat "$err_file")')"
  fi
  if grep -qxF 'argv: metrics off' "$FAKE_BD_LOG"; then
    pass "init-failures: bd metrics off runs before the failure is reported"
  else
    bad "init-failures: bd metrics off runs before the failure is reported"
  fi
  new_head="$(git -C "$STORE" rev-parse --verify HEAD 2>/dev/null || true)"
  count="$(git -C "$STORE" rev-list --count "$before_head..$new_head" 2>/dev/null || true)"
  parent="$(git -C "$STORE" rev-parse --verify "$new_head^" 2>/dev/null || true)"
  after_reflog="$(git -C "$STORE" reflog --format='%H %gs')"
  if [ -f "$STORE/.beads/config.yaml" ] && [ -n "$new_head" ] &&
    [ "$count" = "1" ] && [ "$parent" = "$before_head" ] &&
    ! printf '%s\n' "$after_reflog" | grep -Eq 'commit \(amend\)|reset:'; then
    pass "init-failures: the metrics failure leaves the initialized commit in place with no rewrite"
  else
    bad "init-failures: the metrics failure leaves the initialized commit in place with no rewrite"
  fi
}

# `beads sync` publishes from the store: it resolves the store, runs
# `bd dolt push` with the store root as its working directory even when invoked
# from the base, creates no `.beads` under the base, and relays stdout and
# stderr with the status redaction. The refusal matrix is a later task.
case_sync() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "sync: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "sync: .devcontainer/bin/beads exists"

  # Distinct secret markers prove the credential is removed, not just moved.
  # The normal lines must survive unchanged on their own stream.
  local stdout_secret='sync-secret-3e8b'
  local stderr_secret='sync-token-6f1c'
  local normal_out='pushed 4 commits to dolt remote'
  local normal_err='warning: dolt remote acknowledged the push'
  local stdout_text="${normal_out}"$'\n'"$(credential_url carol "$stdout_secret" example.invalid private/ledger.git)"
  local stderr_text="${normal_err}"$'\n'"access_token=${stderr_secret}"

  local out_file="$ROOT/sync.out" err_file="$ROOT/sync.err"
  local out="" status=0
  run_sync() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local base_before store_before base_after store_after
  base_before="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_before="$(git -C "$STORE" status --porcelain --untracked-files=all)"

  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_PUSH_OUT="$stdout_text" FAKE_BD_PUSH_ERR="$stderr_text" \
    "$helper" sync

  if [ "$status" -eq 0 ]; then
    pass "sync: a successful bd dolt push exits 0"
  else
    bad "sync: a successful bd dolt push exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qxF 'argv: dolt push' "$FAKE_BD_LOG"; then
    pass "sync: bd dolt push runs"
  else
    bad "sync: bd dolt push runs (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'dolt push')" = "cwd: $STORE" ]; then
    pass "sync: bd dolt push runs at the store root when invoked from the base"
  else
    bad "sync: bd dolt push runs at the store root when invoked from the base (got '$(bd_cwd_for 'dolt push')')"
  fi

  # The normal stdout line survives unchanged and the userinfo credential is
  # replaced while the URL host and path stay readable.
  if grep -qxF -- "$normal_out" "$out_file"; then
    pass "sync: a normal stdout line survives"
  else
    bad "sync: a normal stdout line survives (got '$out')"
  fi
  if ! grep -qF -- "$stdout_secret" "$out_file"; then
    pass "sync: the stdout userinfo credential is removed"
  else
    bad "sync: the stdout userinfo credential is removed (got '$out')"
  fi
  if grep -qF -- 'https://[REDACTED]@example.invalid/private/ledger.git' "$out_file"; then
    pass "sync: the stdout credential is replaced and the URL survives"
  else
    bad "sync: the stdout credential is replaced and the URL survives (got '$out')"
  fi

  # The normal stderr line survives unchanged and the token shape is replaced.
  if grep -qxF -- "$normal_err" "$err_file"; then
    pass "sync: a normal stderr line survives"
  else
    bad "sync: a normal stderr line survives (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$stderr_secret" "$err_file"; then
    pass "sync: the stderr token credential is removed"
  else
    bad "sync: the stderr token credential is removed (got '$(cat "$err_file")')"
  fi
  if grep -qF -- 'access_token=[REDACTED]' "$err_file"; then
    pass "sync: the stderr token credential is replaced"
  else
    bad "sync: the stderr token credential is replaced (got '$(cat "$err_file")')"
  fi

  # Publishing from the base must not write to the base: its tracked and
  # untracked state is unchanged and no `.beads` directory appears there.
  base_after="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_after="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  if [ "$base_after" = "$base_before" ]; then
    pass "sync: the base fixture tracked set is unchanged"
  else
    bad "sync: the base fixture tracked set is unchanged ($base_after)"
  fi
  if [ "$store_after" = "$store_before" ]; then
    pass "sync: the store fixture tracked set is unchanged"
  else
    bad "sync: the store fixture tracked set is unchanged ($store_after)"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "sync: no .beads directory is created"
  else
    bad "sync: no .beads directory is created"
  fi

  # A nonzero bd exit becomes helper exit 1 and its stderr is still redacted.
  local failure
  for failure in 1 3; do
    : >"$FAKE_BD_LOG"
    run_sync env PATH="$FAKE_BIN:$PATH" FAKE_BD_PUSH_STATUS="$failure" \
      FAKE_BD_PUSH_ERR="dolt push failed (${failure}): token=fail-secret-${failure}; remote rejected the push" \
      "$helper" sync
    if [ "$status" -eq 1 ]; then
      pass "sync: bd exit $failure becomes helper exit 1"
    else
      bad "sync: bd exit $failure becomes helper exit 1 (got $status)"
    fi
    if ! grep -qF -- "fail-secret-${failure}" "$err_file" &&
      grep -qF -- '[REDACTED]' "$err_file"; then
      pass "sync: bd exit $failure stderr is redacted"
    else
      bad "sync: bd exit $failure stderr is redacted (got '$(cat "$err_file")')"
    fi
    if grep -qF -- 'remote rejected the push' "$err_file"; then
      pass "sync: bd exit $failure non-secret stderr survives"
    else
      bad "sync: bd exit $failure non-secret stderr survives (got '$(cat "$err_file")')"
    fi
  done
}

# `beads sync` refuses every unsafe origin: a missing origin exits 1, a
# credential-bearing origin exits 3, a `drafting.privateRemote` mismatch exits 3,
# and a store origin equal to the base origin exits 3, each without running
# `bd dolt push`. A matching `drafting.privateRemote` still publishes, so the
# checks never refuse every store.
case_sync_refusals() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "sync-refusals: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "sync-refusals: .devcontainer/bin/beads exists"

  local out_file="$ROOT/sync-refusals.out" err_file="$ROOT/sync-refusals.err"
  local out="" status=0
  run_sync() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  # A refusal must never reach `bd dolt push`; the pinned version gate may still
  # log `bd version` before the store is resolved.
  assert_no_push() {
    local label="$1"
    if [ -f "$FAKE_BD_LOG" ] && grep -qxF 'argv: dolt push' "$FAKE_BD_LOG"; then
      bad "sync-refusals: $label pushes nothing (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
    else
      pass "sync-refusals: $label pushes nothing"
    fi
  }

  # A matching drafting.privateRemote does not refuse: sync publishes from the
  # store. This control keeps a mismatch case from passing trivially.
  local store_origin
  store_origin="$(git -C "$STORE" remote get-url origin)"
  git -C "$STORE" config drafting.privateRemote "$store_origin"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dolt push' "$FAKE_BD_LOG" &&
    [ "$(bd_cwd_for 'dolt push')" = "cwd: $STORE" ]; then
    pass "sync-refusals: a matching drafting.privateRemote still publishes from the store"
  else
    bad "sync-refusals: a matching drafting.privateRemote still publishes from the store (got $status: $out $(cat "$err_file"))"
  fi
  git -C "$STORE" config --unset drafting.privateRemote

  # F1: a normalized match between the store origin and drafting.privateRemote
  # (https vs scp) still publishes.
  git -C "$STORE" remote set-url origin "https://example.invalid/owner/repo.git"
  git -C "$STORE" config drafting.privateRemote "git@example.invalid:owner/repo"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dolt push' "$FAKE_BD_LOG"; then
    pass "sync-refusals: a normalized drafting.privateRemote match still publishes"
  else
    bad "sync-refusals: a normalized drafting.privateRemote match still publishes (got $status: $out $(cat "$err_file"))"
  fi
  git -C "$STORE" config --unset drafting.privateRemote

  # F1: a push URL that differs from a matching privateRemote is refused.
  git -C "$STORE" remote set-url origin "https://example.invalid/owner/repo.git"
  git -C "$STORE" remote set-url --push origin \
    "https://example.invalid/other/repo.git"
  git -C "$STORE" config drafting.privateRemote \
    "https://example.invalid/owner/repo"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 3 ]; then
    pass "sync-refusals: a push URL that differs from drafting.privateRemote exits 3"
  else
    bad "sync-refusals: a push URL that differs from drafting.privateRemote exits 3 (got $status: $out $(cat "$err_file"))"
  fi
  assert_no_push "the push-URL mismatch refusal"
  git -C "$STORE" config --unset drafting.privateRemote

  # A store with no origin exits 1 and pushes nothing.
  git -C "$STORE" remote remove origin
  if ! git -C "$STORE" remote get-url origin >/dev/null 2>&1; then
    pass "sync-refusals: the no-origin fixture has no origin"
  else
    bad "sync-refusals: the no-origin fixture has no origin"
  fi
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 1 ]; then
    pass "sync-refusals: a missing origin exits 1"
  else
    bad "sync-refusals: a missing origin exits 1 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'origin' "$err_file"; then
    pass "sync-refusals: the missing-origin refusal names the origin"
  else
    bad "sync-refusals: the missing-origin refusal names the origin (got '$(cat "$err_file")')"
  fi
  assert_no_push "the missing-origin refusal"

  # A credential-bearing origin exits 3 and pushes nothing without echoing the
  # credential. The synthetic token is generated so no literal lives here.
  local secret="smoke-$$-${RANDOM}-secret"
  git -C "$STORE" remote add origin \
    "$(credential_url user "$secret" example.invalid store.git)"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 3 ]; then
    pass "sync-refusals: a credential-bearing origin exits 3"
  else
    bad "sync-refusals: a credential-bearing origin exits 3 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'credential' "$err_file"; then
    pass "sync-refusals: the credential-origin refusal names the credential"
  else
    bad "sync-refusals: the credential-origin refusal names the credential (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$secret" "$err_file" && ! grep -qF -- "$secret" "$out_file"; then
    pass "sync-refusals: the credential-origin refusal does not echo the credential"
  else
    bad "sync-refusals: the credential-origin refusal does not echo the credential"
  fi
  assert_no_push "the credential-origin refusal"

  # A drafting.privateRemote that differs from the store origin exits 3.
  git -C "$STORE" remote set-url origin "$ROOT/store-origin.git"
  git -C "$STORE" config drafting.privateRemote "$ROOT/other-origin.git"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 3 ]; then
    pass "sync-refusals: a drafting.privateRemote mismatch exits 3"
  else
    bad "sync-refusals: a drafting.privateRemote mismatch exits 3 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qF 'drafting.privateRemote' "$err_file"; then
    pass "sync-refusals: the mismatch refusal names drafting.privateRemote"
  else
    bad "sync-refusals: the mismatch refusal names drafting.privateRemote (got '$(cat "$err_file")')"
  fi
  assert_no_push "the drafting.privateRemote mismatch refusal"

  # Re-assert the provenance rule at sync: a store origin equal to the base
  # origin exits 3 and pushes nothing even with no drafting.privateRemote set.
  git -C "$STORE" config --unset drafting.privateRemote
  git -C "$STORE" remote set-url origin "$(git -C "$BASE" remote get-url origin)"
  : >"$FAKE_BD_LOG"
  run_sync env PATH="$FAKE_BIN:$PATH" "$helper" sync
  if [ "$status" -eq 3 ]; then
    pass "sync-refusals: a store origin equal to the base origin exits 3"
  else
    bad "sync-refusals: a store origin equal to the base origin exits 3 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'base origin' "$err_file"; then
    pass "sync-refusals: the base-origin refusal names the base origin"
  else
    bad "sync-refusals: the base-origin refusal names the base origin (got '$(cat "$err_file")')"
  fi
  assert_no_push "the base-origin refusal"
}

# `beads bootstrap` restores the cloned ledger in the store: `bd bootstrap` runs
# with the store root as cwd and no remote argument, the restored output is
# relayed with the `status` redaction, an invocation from the base leaves no
# ledger in the base, an extra argument is a usage error that runs no bootstrap,
# and missing metadata or a missing store creates no store or ledger.
case_bootstrap() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "bootstrap: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "bootstrap: .devcontainer/bin/beads exists"

  # Distinct secret markers prove the credential is removed, not just moved.
  # The normal restored-ledger lines must survive unchanged on their stream.
  local stdout_secret='bootstrap-secret-5d2a'
  local stderr_secret='bootstrap-token-8b4e'
  local normal_out='restored ledger: bd-101, bd-102'
  local normal_err='warning: restored from the dolt remote'
  local stdout_text="${normal_out}"$'\n'"$(credential_url dave "$stdout_secret" example.invalid private/ledger)"
  local stderr_text="${normal_err}"$'\n'"access_token=${stderr_secret}"

  local out_file="$ROOT/bootstrap.out" err_file="$ROOT/bootstrap.err"
  local out="" status=0
  run_bootstrap() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
  }

  local base_before store_before base_after store_after
  base_before="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_before="$(git -C "$STORE" status --porcelain --untracked-files=all)"

  : >"$FAKE_BD_LOG"
  run_bootstrap env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_BOOTSTRAP_OUT="$stdout_text" \
    FAKE_BD_BOOTSTRAP_ERR="$stderr_text" \
    "$helper" bootstrap

  if [ "$status" -eq 0 ]; then
    pass "bootstrap: a successful bd bootstrap exits 0"
  else
    bad "bootstrap: a successful bd bootstrap exits 0 (got $status: $out $(cat "$err_file"))"
  fi
  # The exact logged argv proves the helper passed no remote argument.
  if grep -qxF 'argv: bootstrap' "$FAKE_BD_LOG"; then
    pass "bootstrap: bd bootstrap runs with no remote argument"
  else
    bad "bootstrap: bd bootstrap runs with no remote argument (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for bootstrap)" = "cwd: $STORE" ]; then
    pass "bootstrap: bd bootstrap runs at the store root from the base"
  else
    bad "bootstrap: bd bootstrap runs at the store root from the base (got '$(bd_cwd_for bootstrap)')"
  fi

  # The normal restored-ledger stdout survives and the userinfo credential is
  # replaced while the URL host and path stay readable.
  if grep -qxF -- "$normal_out" "$out_file"; then
    pass "bootstrap: a normal restored stdout line survives"
  else
    bad "bootstrap: a normal restored stdout line survives (got '$out')"
  fi
  if ! grep -qF -- "$stdout_secret" "$out_file"; then
    pass "bootstrap: the stdout userinfo credential is removed"
  else
    bad "bootstrap: the stdout userinfo credential is removed (got '$out')"
  fi
  if grep -qF -- 'https://[REDACTED]@example.invalid/private/ledger' "$out_file"; then
    pass "bootstrap: the stdout credential is replaced and the URL survives"
  else
    bad "bootstrap: the stdout credential is replaced and the URL survives (got '$out')"
  fi

  # The normal stderr line survives and the token shape is replaced.
  if grep -qxF -- "$normal_err" "$err_file"; then
    pass "bootstrap: a normal stderr line survives"
  else
    bad "bootstrap: a normal stderr line survives (got '$(cat "$err_file")')"
  fi
  if ! grep -qF -- "$stderr_secret" "$err_file"; then
    pass "bootstrap: the stderr token credential is removed"
  else
    bad "bootstrap: the stderr token credential is removed (got '$(cat "$err_file")')"
  fi
  if grep -qF -- 'access_token=[REDACTED]' "$err_file"; then
    pass "bootstrap: the stderr token credential is replaced"
  else
    bad "bootstrap: the stderr token credential is replaced (got '$(cat "$err_file")')"
  fi

  # Restoring from the base stays out of the base and the helper itself creates
  # no store or ledger in either location.
  base_after="$(git -C "$BASE" status --porcelain --untracked-files=all)"
  store_after="$(git -C "$STORE" status --porcelain --untracked-files=all)"
  if [ "$base_after" = "$base_before" ]; then
    pass "bootstrap: the base fixture tracked set is unchanged"
  else
    bad "bootstrap: the base fixture tracked set is unchanged ($base_after)"
  fi
  if [ "$store_after" = "$store_before" ]; then
    pass "bootstrap: the store fixture tracked set is unchanged"
  else
    bad "bootstrap: the store fixture tracked set is unchanged ($store_after)"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "bootstrap: no .beads directory is created"
  else
    bad "bootstrap: no .beads directory is created"
  fi

  # An extra argument is a usage error and runs no bootstrap at all.
  : >"$FAKE_BD_LOG"
  run_bootstrap env PATH="$FAKE_BIN:$PATH" "$helper" bootstrap extra
  if [ "$status" -eq 2 ]; then
    pass "bootstrap: an extra argument exits 2"
  else
    bad "bootstrap: an extra argument exits 2 (got $status: $out $(cat "$err_file"))"
  fi
  if grep -qi 'no remote argument' "$err_file"; then
    pass "bootstrap: the extra-argument error names the remote argument"
  else
    bad "bootstrap: the extra-argument error names the remote argument (got '$(cat "$err_file")')"
  fi
  if ! grep -q '^argv: bootstrap' "$FAKE_BD_LOG"; then
    pass "bootstrap: an extra argument runs no bd bootstrap"
  else
    bad "bootstrap: an extra argument runs no bd bootstrap"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "bootstrap: an extra argument creates no ledger"
  else
    bad "bootstrap: an extra argument creates no ledger"
  fi

  # Missing metadata exits 1, names store.yaml, and runs no bootstrap.
  mv -- "$STORE/.openspec-store/store.yaml" "$ROOT/store.yaml.off"
  : >"$FAKE_BD_LOG"
  run_bootstrap env PATH="$FAKE_BIN:$PATH" "$helper" bootstrap
  if [ "$status" -eq 1 ]; then
    pass "bootstrap: missing metadata exits 1"
  else
    bad "bootstrap: missing metadata exits 1 (got $status)"
  fi
  if grep -qF '.openspec-store/store.yaml' "$err_file"; then
    pass "bootstrap: missing metadata names store.yaml"
  else
    bad "bootstrap: missing metadata names store.yaml (got '$(cat "$err_file")')"
  fi
  if ! grep -q '^argv: bootstrap' "$FAKE_BD_LOG"; then
    pass "bootstrap: missing metadata runs no bd bootstrap"
  else
    bad "bootstrap: missing metadata runs no bd bootstrap"
  fi
  if [ ! -e "$BASE/.beads" ] && [ ! -e "$STORE/.beads" ]; then
    pass "bootstrap: missing metadata creates no ledger"
  else
    bad "bootstrap: missing metadata creates no ledger"
  fi
  mv -- "$ROOT/store.yaml.off" "$STORE/.openspec-store/store.yaml"

  # A resolver root that does not exist is refused without creating the store.
  local absent_store="$ROOT/absent-store"
  : >"$FAKE_BD_LOG"
  run_bootstrap env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$absent_store" \
    "$helper" bootstrap
  if [ "$status" -eq 1 ]; then
    pass "bootstrap: a missing store directory exits 1"
  else
    bad "bootstrap: a missing store directory exits 1 (got $status)"
  fi
  if [ ! -e "$absent_store" ]; then
    pass "bootstrap: a missing store directory is not created"
  else
    bad "bootstrap: a missing store directory is not created"
  fi
  if ! grep -q '^argv: bootstrap' "$FAKE_BD_LOG"; then
    pass "bootstrap: a missing store directory runs no bd bootstrap"
  else
    bad "bootstrap: a missing store directory runs no bd bootstrap"
  fi

  # A nonzero bd exit becomes helper exit 1 and its stderr is still redacted.
  : >"$FAKE_BD_LOG"
  run_bootstrap env PATH="$FAKE_BIN:$PATH" FAKE_BD_BOOTSTRAP_STATUS=3 \
    FAKE_BD_BOOTSTRAP_ERR="bootstrap failed: token=fail-secret-bootstrap" \
    "$helper" bootstrap
  if [ "$status" -eq 1 ]; then
    pass "bootstrap: bd exit 3 becomes helper exit 1"
  else
    bad "bootstrap: bd exit 3 becomes helper exit 1 (got $status)"
  fi
  if ! grep -qF -- 'fail-secret-bootstrap' "$err_file" &&
    grep -qF -- '[REDACTED]' "$err_file"; then
    pass "bootstrap: a bd failure stderr is redacted"
  else
    bad "bootstrap: a bd failure stderr is redacted (got '$(cat "$err_file")')"
  fi
}

# `doctor` prints one OK/WARN/FAIL line for each of the eight checks, exits 4
# when no store resolves, exits 1 on any FAIL, and exits 0 with warnings unless
# --strict. An uninitialized ledger warns. The store ID and a redacted path are
# printed, never the absolute store path.
case_doctor() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "doctor: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "doctor: .devcontainer/bin/beads exists"

  local out_file="$ROOT/doctor.out" err_file="$ROOT/doctor.err"
  local out="" err="" status=0
  run_doctor() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
    err="$(cat "$err_file")"
  }

  # A PATH with the ordinary tools and the fake openspec but no bd, so the
  # doctor version check fails without the global gate exiting.
  local no_bd="$ROOT/no-bd-bin" tool tool_path
  mkdir -p "$no_bd"
  for tool in bash env readlink dirname python3 git sed grep awk cat; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tool_path" ] || continue
    ln -sf -- "$tool_path" "$no_bd/$tool"
  done
  ln -sf -- "$FAKE_BIN/openspec" "$no_bd/openspec"

  # No store resolves: exit 4.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_STORE_MISSING=1 "$helper" doctor
  if [ "$status" -eq 4 ]; then
    pass "doctor: no store exits 4"
  else
    bad "doctor: no store exits 4 (got $status: $out $err)"
  fi

  # An uninitialized ledger is a WARN: exit 0, and exit 1 under --strict.
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: an uninitialized ledger exits 0"
  else
    bad "doctor: an uninitialized ledger exits 0 (got $status: $out $err)"
  fi
  if printf '%s\n' "$out" | grep -q '^WARN tracked-beads '; then
    pass "doctor: an uninitialized ledger warns on the tracked set"
  else
    bad "doctor: an uninitialized ledger warns on the tracked set (got '$out')"
  fi
  if [ "$(count_doctor_checks "$out")" -eq 8 ]; then
    pass "doctor: an uninitialized ledger prints eight checks"
  else
    bad "doctor: an uninitialized ledger prints eight checks (got '$(count_doctor_checks "$out")': $out)"
  fi
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor --strict
  if [ "$status" -eq 1 ]; then
    pass "doctor: --strict turns an uninitialized ledger warning into exit 1"
  else
    bad "doctor: --strict turns an uninitialized ledger warning into exit 1 (got $status)"
  fi

  # Initialize the ledger through the helper so the tracked and ignored checks
  # see the accepted shape.
  if ! (cd "$BASE" && PATH="$FAKE_BIN:$PATH" "$helper" init) \
    >"$ROOT/doctor-init.out" 2>"$ROOT/doctor-init.err"; then
    bad "doctor: setup init succeeds ($(cat "$ROOT/doctor-init.err"))"
    return 0
  fi
  pass "doctor: setup init succeeds"

  # Healthy store: eight OK lines, exit 0, the ID and a redacted path, never the
  # absolute store path.
  : >"$FAKE_BD_LOG"
  : >"$FAKE_OPENSPEC_LOG"
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: a healthy store exits 0"
  else
    bad "doctor: a healthy store exits 0 (got $status: $out $err)"
  fi
  local check
  for check in bd-version metadata registration health tracked-beads \
    ignored-database hooks-path store-id; do
    if printf '%s\n' "$out" | grep -q "^OK $check"; then
      pass "doctor: a healthy store reports $check OK"
    else
      bad "doctor: a healthy store reports $check OK (got '$out')"
    fi
  done
  if [ "$(count_doctor_checks "$out")" -eq 8 ]; then
    pass "doctor: a healthy store prints eight checks"
  else
    bad "doctor: a healthy store prints eight checks (got '$(count_doctor_checks "$out")': $out)"
  fi
  if ! printf '%s\n' "$out" | grep -Eq '^(WARN|FAIL) '; then
    pass "doctor: a healthy store has no WARN or FAIL line"
  else
    bad "doctor: a healthy store has no WARN or FAIL line (got '$out')"
  fi
  if printf '%s\n' "$out" | grep -qF -- "$FAKE_STORE_ID"; then
    pass "doctor: prints the store ID"
  else
    bad "doctor: prints the store ID (got '$out')"
  fi
  if printf '%s\n' "$out" | grep -qF -- '[REDACTED]'; then
    pass "doctor: prints a redacted path"
  else
    bad "doctor: prints a redacted path (got '$out')"
  fi
  if ! printf '%s\n%s\n' "$out" "$err" | grep -qF -- "$STORE"; then
    pass "doctor: never prints the absolute store path"
  else
    bad "doctor: never prints the absolute store path"
  fi

  # A version above the tested 1.3.4 within the accepted range warns and exits
  # 0, or exits 1 under --strict.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_BD_VERSION=1.4.0 "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: bd 1.4.0 exits 0"
  else
    bad "doctor: bd 1.4.0 exits 0 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^WARN bd-version '; then
    pass "doctor: bd 1.4.0 warns"
  else
    bad "doctor: bd 1.4.0 warns (got '$out')"
  fi
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_BD_VERSION=1.4.0 "$helper" doctor --strict
  if [ "$status" -eq 1 ]; then
    pass "doctor: --strict fails bd 1.4.0"
  else
    bad "doctor: --strict fails bd 1.4.0 (got $status)"
  fi

  # An out-of-range version fails the version check and exits 1.
  local version
  for version in 1.3.3 2.0.0; do
    run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_BD_VERSION="$version" "$helper" doctor
    if [ "$status" -eq 1 ]; then
      pass "doctor: bd $version exits 1"
    else
      bad "doctor: bd $version exits 1 (got $status)"
    fi
    if printf '%s\n' "$out" | grep -q '^FAIL bd-version '; then
      pass "doctor: bd $version fails the version check"
    else
      bad "doctor: bd $version fails the version check (got '$out')"
    fi
  done

  # Unparsable version output fails instead of exiting at the global gate.
  run_doctor env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_VERSION_LINE='bd version banana' "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: an unparsable bd version exits 1"
  else
    bad "doctor: an unparsable bd version exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL bd-version '; then
    pass "doctor: an unparsable bd version fails the version check"
  else
    bad "doctor: an unparsable bd version fails the version check (got '$out')"
  fi

  # Missing bd prints a FAIL line, not a die-at-gate exit, and still prints all
  # eight checks.
  run_doctor env PATH="$no_bd" "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: missing bd exits 1"
  else
    bad "doctor: missing bd exits 1 (got $status: $out $err)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL bd-version '; then
    pass "doctor: missing bd fails the version check"
  else
    bad "doctor: missing bd fails the version check (got '$out')"
  fi
  if ! grep -q '^beads: bd is required' "$err_file"; then
    pass "doctor: missing bd does not die at the global gate"
  else
    bad "doctor: missing bd does not die at the global gate (got '$err')"
  fi
  if [ "$(count_doctor_checks "$out")" -eq 8 ]; then
    pass "doctor: missing bd still prints eight checks"
  else
    bad "doctor: missing bd still prints eight checks (got '$(count_doctor_checks "$out")': $out)"
  fi

  # Missing metadata prints FAIL metadata, not a die-at-gate exit.
  mv -- "$STORE/.openspec-store/store.yaml" "$ROOT/store.yaml.off"
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: missing metadata exits 1"
  else
    bad "doctor: missing metadata exits 1 (got $status: $out $err)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL metadata '; then
    pass "doctor: missing metadata fails the metadata check"
  else
    bad "doctor: missing metadata fails the metadata check (got '$out')"
  fi
  if [ "$(count_doctor_checks "$out")" -eq 8 ]; then
    pass "doctor: missing metadata still prints eight checks"
  else
    bad "doctor: missing metadata still prints eight checks (got '$(count_doctor_checks "$out")': $out)"
  fi
  mv -- "$ROOT/store.yaml.off" "$STORE/.openspec-store/store.yaml"

  # Unregistered store fails registration.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_OPENSPEC_UNREGISTERED=1 \
    "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: an unregistered store exits 1"
  else
    bad "doctor: an unregistered store exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL registration '; then
    pass "doctor: an unregistered store fails the registration check"
  else
    bad "doctor: an unregistered store fails the registration check (got '$out')"
  fi

  # Unhealthy store fails health.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_OPENSPEC_UNHEALTHY=1 "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: an unhealthy store exits 1"
  else
    bad "doctor: an unhealthy store exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL health '; then
    pass "doctor: an unhealthy store fails the health check"
  else
    bad "doctor: an unhealthy store fails the health check (got '$out')"
  fi

  # Malformed openspec JSON fails registration rather than succeeding.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_OPENSPEC_MALFORMED=1 "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: malformed openspec JSON exits 1"
  else
    bad "doctor: malformed openspec JSON exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL registration '; then
    pass "doctor: malformed openspec JSON fails the registration check"
  else
    bad "doctor: malformed openspec JSON fails the registration check (got '$out')"
  fi

  # Valid JSON of the wrong shape (an array) fails registration and health
  # cleanly: a FAIL line, no Python traceback on stderr.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_OPENSPEC_ARRAY=1 "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: non-object openspec JSON exits 1"
  else
    bad "doctor: non-object openspec JSON exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL registration '; then
    pass "doctor: non-object openspec JSON fails the registration check"
  else
    bad "doctor: non-object openspec JSON fails the registration check (got '$out')"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL health '; then
    pass "doctor: non-object openspec JSON fails the health check"
  else
    bad "doctor: non-object openspec JSON fails the health check (got '$out')"
  fi
  if ! printf '%s\n%s\n' "$out" "$err" |
    grep -qE 'Traceback|AttributeError|TypeError'; then
    pass "doctor: non-object openspec JSON prints no Python traceback"
  else
    bad "doctor: non-object openspec JSON prints no Python traceback (got '$err')"
  fi

  # A required file missing from the tracked set fails.
  git -C "$STORE" rm --cached -q -- .beads/config.yaml
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: an untracked required file exits 1"
  else
    bad "doctor: an untracked required file exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL tracked-beads '; then
    pass "doctor: an untracked required file fails the tracked check"
  else
    bad "doctor: an untracked required file fails the tracked check (got '$out')"
  fi
  git -C "$STORE" reset -q -- .beads/config.yaml

  # An ignored database that no longer matches git check-ignore fails.
  : >"$STORE/.beads/.gitignore"
  : >"$STORE/.gitignore"
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: an unignored database exits 1"
  else
    bad "doctor: an unignored database exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL ignored-database '; then
    pass "doctor: an unignored database fails the ignored check"
  else
    bad "doctor: an unignored database fails the ignored check (got '$out')"
  fi
  git -C "$STORE" checkout -- .beads/.gitignore .gitignore

  # An unset core.hooksPath warns and exits 0, or exits 1 under --strict.
  git -C "$STORE" config --unset core.hooksPath
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: an unset core.hooksPath exits 0"
  else
    bad "doctor: an unset core.hooksPath exits 0 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^WARN hooks-path '; then
    pass "doctor: an unset core.hooksPath warns"
  else
    bad "doctor: an unset core.hooksPath warns (got '$out')"
  fi
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor --strict
  if [ "$status" -eq 1 ]; then
    pass "doctor: --strict fails an unset core.hooksPath warning"
  else
    bad "doctor: --strict fails an unset core.hooksPath warning (got $status)"
  fi

  # An absolute core.hooksPath is redacted: the line is OK hooks-path
  # [REDACTED], and the absolute value never appears.
  git -C "$STORE" config core.hooksPath "$STORE/.githooks"
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: an absolute core.hooksPath exits 0"
  else
    bad "doctor: an absolute core.hooksPath exits 0 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -qx 'OK hooks-path \[REDACTED\]'; then
    pass "doctor: an absolute core.hooksPath prints [REDACTED]"
  else
    bad "doctor: an absolute core.hooksPath prints [REDACTED] (got '$out')"
  fi
  if ! printf '%s\n%s\n' "$out" "$err" | grep -qF -- "$STORE/.githooks"; then
    pass "doctor: an absolute core.hooksPath never prints the absolute path"
  else
    bad "doctor: an absolute core.hooksPath never prints the absolute path"
  fi
  git -C "$STORE" config core.hooksPath .githooks

  # A missing optional README warns and exits 0, or exits 1 under --strict.
  git -C "$STORE" rm --cached -q -- .beads/README.md
  rm -f -- "$STORE/.beads/README.md"
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "doctor: a missing optional README exits 0"
  else
    bad "doctor: a missing optional README exits 0 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^WARN tracked-beads '; then
    pass "doctor: a missing optional README warns"
  else
    bad "doctor: a missing optional README warns (got '$out')"
  fi
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor --strict
  if [ "$status" -eq 1 ]; then
    pass "doctor: --strict fails a missing optional README warning"
  else
    bad "doctor: --strict fails a missing optional README warning (got $status)"
  fi
  git -C "$STORE" checkout HEAD -- .beads/README.md

  # A resolver ID that differs from the metadata ID fails the store-id check.
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_STORE_PATH_ID=other-id \
    "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "doctor: a store ID mismatch exits 1"
  else
    bad "doctor: a store ID mismatch exits 1 (got $status)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL store-id '; then
    pass "doctor: a store ID mismatch fails the store-id check"
  else
    bad "doctor: a store ID mismatch fails the store-id check (got '$out')"
  fi

  # A store whose top level equals the base is refused with exit 3 before any
  # bd call, and the refusal never prints the absolute base/store path.
  : >"$FAKE_BD_LOG"
  run_doctor env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$BASE" "$helper" doctor
  if [ "$status" -eq 3 ]; then
    pass "doctor: a base-root store exits 3"
  else
    bad "doctor: a base-root store exits 3 (got $status: $out $err)"
  fi
  if printf '%s\n' "$err" | grep -q 'refusing store inside the base checkout'; then
    pass "doctor: a base-root store prints the provenance refusal"
  else
    bad "doctor: a base-root store prints the provenance refusal (got '$err')"
  fi
  if ! printf '%s\n%s\n' "$out" "$err" | grep -qF -- "$BASE"; then
    pass "doctor: a base-root store never prints the absolute path"
  else
    bad "doctor: a base-root store never prints the absolute path (got '$out $err')"
  fi
  if ! grep -q '^argv: version' "$FAKE_BD_LOG"; then
    pass "doctor: a base-root store runs no bd command"
  else
    bad "doctor: a base-root store runs no bd command ($(cat "$FAKE_BD_LOG"))"
  fi

  # An unknown option is a usage error.
  run_doctor env PATH="$FAKE_BIN:$PATH" "$helper" doctor --bogus
  if [ "$status" -eq 2 ]; then
    pass "doctor: an unknown option exits 2"
  else
    bad "doctor: an unknown option exits 2 (got $status)"
  fi
}

# `beads` treats its inputs as untrusted: the prefix must match
# `[A-Za-z0-9][A-Za-z0-9._-]*` before any bd call, and every credential shape
# is redacted from every command's stdout and stderr. The redactor fails closed,
# survives non-UTF-8 bytes, and helper diagnostics are redacted too. The
# synthetic shapes are assembled at runtime so this file carries no credential.
case_safe_inputs() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "safe-inputs: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "safe-inputs: .devcontainer/bin/beads exists"

  local out_file="$ROOT/safe-inputs.out" err_file="$ROOT/safe-inputs.err"
  local out="" err="" status=0
  run_beads() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
    err="$(cat "$err_file")"
  }

  # A PATH with the ordinary tools but no bd: a bad prefix must exit 2 before
  # the bd check, and nothing may reach the fake bd.
  local no_bd="$ROOT/no-bd-bin" tool tool_path
  mkdir -p "$no_bd"
  for tool in bash env readlink dirname python3 git sed grep awk cat; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tool_path" ] || continue
    ln -sf -- "$tool_path" "$no_bd/$tool"
  done

  local bad_prefix
  for bad_prefix in '' '-x' 'dev;base' 'dev base' 'dev$(id)' 'dev|base'; do
    : >"$FAKE_BD_LOG"
    run_beads env PATH="$FAKE_BIN:$PATH" "$helper" init --prefix "$bad_prefix"
    if [ "$status" -eq 2 ]; then
      pass "safe-inputs: prefix '$bad_prefix' exits 2"
    else
      bad "safe-inputs: prefix '$bad_prefix' exits 2 (got $status: $err)"
    fi
    if ! grep -q '^argv:' "$FAKE_BD_LOG"; then
      pass "safe-inputs: prefix '$bad_prefix' runs no bd command"
    else
      bad "safe-inputs: prefix '$bad_prefix' runs no bd command ($(cat "$FAKE_BD_LOG"))"
    fi
  done

  # A missing value is a usage error before any bd call.
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$FAKE_BIN:$PATH" "$helper" init --prefix
  if [ "$status" -eq 2 ]; then
    pass "safe-inputs: a missing prefix value exits 2"
  else
    bad "safe-inputs: a missing prefix value exits 2 (got $status: $err)"
  fi
  if ! grep -q '^argv:' "$FAKE_BD_LOG"; then
    pass "safe-inputs: a missing prefix value runs no bd command"
  else
    bad "safe-inputs: a missing prefix value runs no bd command"
  fi

  # The prefix is validated before the bd check, so `init --prefix -x` exits 2
  # even with no bd on PATH.
  run_beads env PATH="$no_bd" "$helper" init --prefix -x
  if [ "$status" -eq 2 ]; then
    pass "safe-inputs: a leading-dash prefix exits 2 with no bd"
  else
    bad "safe-inputs: a leading-dash prefix exits 2 with no bd (got $status: $err)"
  fi

  # The helper never uses eval.
  if grep -nE '(^|[^[:alnum:]_])eval([^[:alnum:]_]|$)' "$source" >/dev/null; then
    bad "safe-inputs: the helper uses no eval"
  else
    pass "safe-inputs: the helper uses no eval"
  fi

  # A valid prefix reaches bd as one argument, after the skip flags.
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$FAKE_BIN:$PATH" "$helper" init --prefix devbase.v2
  if [ "$status" -eq 0 ]; then
    pass "safe-inputs: a valid prefix is accepted"
  else
    bad "safe-inputs: a valid prefix is accepted (got $status: $out $err)"
  fi
  if grep -qxF 'argv: init --skip-agents --skip-hooks --prefix devbase.v2' \
    "$FAKE_BD_LOG"; then
    pass "safe-inputs: a valid prefix reaches bd as one quoted argument"
  else
    bad "safe-inputs: a valid prefix reaches bd as one quoted argument (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi

  # Synthetic credential shapes, assembled from fragments so this test source
  # carries no literal credential.
  local gh_prefix='ghp'"_"
  local fine_prefix='github'"_pat"'_'
  local gl_prefix='glpat'"-"
  local cloud_prefix='AK'"IA"
  local priv_begin='-----BE'"GIN RSA PRIVATE KEY-----"
  local priv_end='-----END RSA PRIVATE KEY-----'
  local pgp_begin='-----BE'"GIN PGP PRIVATE KEY BLOCK-----"
  local pgp_end='-----END PGP PRIVATE KEY BLOCK-----'
  local auth_word='Authori''zation'
  local bearer_word='Bea''rer'
  local gh_secret="${gh_prefix}$(printf 'a%.0s' $(seq 1 24))"
  local fine_secret="${fine_prefix}$(printf 'b%.0s' $(seq 1 24))"
  local gl_secret="${gl_prefix}$(printf 'c%.0s' $(seq 1 24))"
  local cloud_secret="${cloud_prefix}$(printf 'D%.0s' $(seq 1 16))"
  local priv_body="private-key-body-${RANDOM}-7f3c"
  local pgp_body="pgp-private-key-body-${RANDOM}-2d8a"
  local bearer_secret="bearer-value-${RANDOM}-8a2d"
  local url_secret="userinfo-password-${RANDOM}-9b1e"
  local assign_secret="token-assignment-${RANDOM}-4c6f"

  local -a secret_labels=(
    github-personal-access-token
    fine-grained-github-token
    gitlab-personal-access-token
    cloud-key-identifier
    private-key-header
    private-key-body
    pgp-private-key-header
    pgp-private-key-body
    bearer-value
    userinfo-password
    token-assignment
  )
  local -a secret_values=(
    "$gh_secret" "$fine_secret" "$gl_secret" "$cloud_secret"
    "$priv_begin" "$priv_body" "$pgp_begin" "$pgp_body"
    "$bearer_secret" "$url_secret" "$assign_secret"
  )

  credential_payload() {
    local marker="$1"
    printf '%s\n' "$marker"
    printf '%s\n%s\n%s\n' "$priv_begin" "$priv_body" "$priv_end"
    printf '%s\n%s\n%s\n' "$pgp_begin" "$pgp_body" "$pgp_end"
    printf '%s: %s %s\n' "$auth_word" "$bearer_word" "$bearer_secret"
    printf '%s\n' "$(credential_url alice "$url_secret" example.invalid private/ledger)"
    printf '%s\n%s\n%s\n%s\n' "$gh_secret" "$fine_secret" "$gl_secret" \
      "$cloud_secret"
    printf 'access_token=%s\n' "$assign_secret"
  }

  credential_line() {
    local url
    url="$(credential_url alice "$url_secret" example.invalid private/ledger)"
    printf '%s %s: %s %s %s %s %s %s %s access_token=%s\n' \
      "$priv_begin" "$auth_word" "$bearer_word" "$bearer_secret" "$url" \
      "$gh_secret" "$fine_secret" "$gl_secret" "$cloud_secret" "$assign_secret"
  }

  check_redaction() {
    local label="$1" i
    for i in "${!secret_values[@]}"; do
      if grep -qF -- "${secret_values[$i]}" "$out_file" "$err_file"; then
        bad "safe-inputs: $label redacts ${secret_labels[$i]}"
      else
        pass "safe-inputs: $label redacts ${secret_labels[$i]}"
      fi
    done
    if grep -qF -- '[REDACTED' "$out_file" &&
      { [ ! -s "$err_file" ] || grep -qF -- '[REDACTED' "$err_file"; }; then
      pass "safe-inputs: $label redacts on stdout and stderr"
    else
      bad "safe-inputs: $label redacts on stdout and stderr (got '$out' / '$err')"
    fi
  }

  # Run a bd-output command with the full synthetic set on both streams; the
  # normal lines survive and every shape is replaced.
  run_output_redaction() {
    local label="$1" command="$2" out_var="$3" err_var="$4"
    local normal_out="safe-inputs $label normal stdout"
    local normal_err="safe-inputs $label normal stderr"
    local payload_out payload_err
    payload_out="$(credential_payload "$normal_out")"
    payload_err="$(credential_payload "$normal_err")"
    : >"$FAKE_BD_LOG"
    run_beads env PATH="$FAKE_BIN:$PATH" "$out_var=$payload_out" \
      "$err_var=$payload_err" "$helper" "$command"
    if [ "$status" -eq 0 ]; then
      pass "safe-inputs: $label exits 0 with credential-bearing output"
    else
      bad "safe-inputs: $label exits 0 with credential-bearing output (got $status: $err)"
    fi
    check_redaction "$label"
    if grep -qxF -- "$normal_out" "$out_file"; then
      pass "safe-inputs: $label preserves a normal stdout line"
    else
      bad "safe-inputs: $label preserves a normal stdout line (got '$out')"
    fi
    if grep -qxF -- "$normal_err" "$err_file"; then
      pass "safe-inputs: $label preserves a normal stderr line"
    else
      bad "safe-inputs: $label preserves a normal stderr line (got '$err')"
    fi
  }

  run_output_redaction status status FAKE_BD_LIST_OUT FAKE_BD_LIST_ERR
  run_output_redaction ready ready FAKE_BD_READY_OUT FAKE_BD_READY_ERR
  run_output_redaction sync sync FAKE_BD_PUSH_OUT FAKE_BD_PUSH_ERR
  run_output_redaction bootstrap bootstrap FAKE_BD_BOOTSTRAP_OUT \
    FAKE_BD_BOOTSTRAP_ERR

  # `doctor` prints helper diagnostics from the store ID, so a credential shape
  # in that ID must be redacted from its header and check lines.
  local metadata="$STORE/.openspec-store/store.yaml"
  local doctor_line
  doctor_line="$(credential_line)"
  cp -- "$metadata" "$ROOT/store.yaml.safe-inputs"
  printf 'version: 1\nid: %s\n' "$doctor_line" >"$metadata"
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ID="$doctor_line" \
    "$helper" doctor
  if [ "$status" -eq 0 ]; then
    pass "safe-inputs: doctor exits 0 with a credential-bearing store ID"
  else
    bad "safe-inputs: doctor exits 0 with a credential-bearing store ID (got $status: $out $err)"
  fi
  check_redaction doctor
  if ! printf '%s\n%s\n' "$out" "$err" |
    grep -qE 'Traceback|AttributeError|TypeError'; then
    pass "safe-inputs: doctor prints no Python traceback"
  else
    bad "safe-inputs: doctor prints no Python traceback (got '$err')"
  fi
  cp -- "$ROOT/store.yaml.safe-inputs" "$metadata"

  # Helper diagnostics are redacted too: a provenance refusal whose message
  # names a token-bearing origin leaks nothing.
  local base_origin_before store_origin_before
  base_origin_before="$(git -C "$BASE" remote get-url origin)"
  store_origin_before="$(git -C "$STORE" remote get-url origin)"
  local token_origin
  token_origin="$(credential_url user "$gh_secret" example.invalid base.git)"
  git -C "$BASE" remote set-url origin "$token_origin"
  git -C "$STORE" remote set-url origin "$token_origin"
  run_beads env PATH="$FAKE_BIN:$PATH" "$helper" status
  if [ "$status" -eq 3 ]; then
    pass "safe-inputs: a token-bearing provenance refusal exits 3"
  else
    bad "safe-inputs: a token-bearing provenance refusal exits 3 (got $status: $err)"
  fi
  if ! grep -qF -- "$gh_secret" "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED]' "$err_file"; then
    pass "safe-inputs: a provenance refusal message is redacted"
  else
    bad "safe-inputs: a provenance refusal message is redacted (got '$err')"
  fi
  git -C "$BASE" remote set-url origin "$base_origin_before"
  git -C "$STORE" remote set-url origin "$store_origin_before"

  # The init refusal message is redacted when the store path carries a token.
  local init_store="$ROOT/${gh_secret}-init-store"
  mkdir -p "$init_store/.openspec-store" "$init_store/.beads"
  printf 'version: 1\nid: %s\n' "$FAKE_STORE_ID" \
    >"$init_store/.openspec-store/store.yaml"
  git init -q "$init_store"
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$init_store" \
    "$helper" init
  if [ "$status" -eq 1 ]; then
    pass "safe-inputs: an existing ledger in a token-bearing store exits 1"
  else
    bad "safe-inputs: an existing ledger in a token-bearing store exits 1 (got $status: $err)"
  fi
  if ! grep -qF -- "$gh_secret" "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED' "$err_file"; then
    pass "safe-inputs: an init refusal message is redacted"
  else
    bad "safe-inputs: an init refusal message is redacted (got '$err')"
  fi
  if ! grep -q '^argv: init' "$FAKE_BD_LOG"; then
    pass "safe-inputs: an init refusal runs no bd init"
  else
    bad "safe-inputs: an init refusal runs no bd init"
  fi

  # The sync refusal message is redacted when the store path carries a token.
  local sync_store="$ROOT/${gl_secret}-sync-store"
  mkdir -p "$sync_store/.openspec-store"
  printf 'version: 1\nid: %s\n' "$FAKE_STORE_ID" \
    >"$sync_store/.openspec-store/store.yaml"
  git init -q "$sync_store"
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$sync_store" \
    "$helper" sync
  if [ "$status" -eq 1 ]; then
    pass "safe-inputs: a token-bearing missing-origin sync exits 1"
  else
    bad "safe-inputs: a token-bearing missing-origin sync exits 1 (got $status: $err)"
  fi
  if ! grep -qF -- "$gl_secret" "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED' "$err_file"; then
    pass "safe-inputs: a sync refusal message is redacted"
  else
    bad "safe-inputs: a sync refusal message is redacted (got '$err')"
  fi

  # A failing redactor fails closed: exit 1 with a diagnostic, never exit 0
  # with empty output.
  local fail_bin="$ROOT/failing-python"
  mkdir -p "$fail_bin"
  cat >"$fail_bin/python3" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod 700 "$fail_bin/python3"
  : >"$FAKE_BD_LOG"
  run_beads env PATH="$fail_bin:$FAKE_BIN:$PATH" \
    FAKE_BD_LIST_OUT='output-that-must-not-print' "$helper" status
  if [ "$status" -eq 1 ]; then
    pass "safe-inputs: a failing redactor exits 1"
  else
    bad "safe-inputs: a failing redactor exits 1 (got $status: $out $err)"
  fi
  if printf '%s\n' "$err" | grep -qi 'redact'; then
    pass "safe-inputs: a failing redactor prints a diagnostic"
  else
    bad "safe-inputs: a failing redactor prints a diagnostic (got '$err')"
  fi
  if ! grep -qF -- 'output-that-must-not-print' "$out_file"; then
    pass "safe-inputs: a failing redactor prints no unredacted output"
  else
    bad "safe-inputs: a failing redactor prints no unredacted output"
  fi

  # Non-UTF-8 bytes are preserved, not silently dropped.
  local raw_file="$ROOT/non-utf8.bin"
  printf 'raw-\377\376-bytes\n' >"$raw_file"
  run_beads env PATH="$FAKE_BIN:$PATH" FAKE_BD_LIST_RAW_FILE="$raw_file" \
    "$helper" status
  if [ "$status" -eq 0 ] && cmp -s -- "$raw_file" "$out_file"; then
    pass "safe-inputs: non-UTF-8 input is preserved"
  else
    bad "safe-inputs: non-UTF-8 input is preserved (got $status: $err)"
  fi

  # A nested malformed openspec JSON shape is a clean FAIL, not a traceback.
  run_beads env PATH="$FAKE_BIN:$PATH" FAKE_OPENSPEC_NESTED=1 \
    "$helper" doctor
  if [ "$status" -eq 1 ]; then
    pass "safe-inputs: nested malformed openspec JSON exits 1"
  else
    bad "safe-inputs: nested malformed openspec JSON exits 1 (got $status: $out $err)"
  fi
  if printf '%s\n' "$out" | grep -q '^FAIL health '; then
    pass "safe-inputs: nested malformed openspec JSON fails health"
  else
    bad "safe-inputs: nested malformed openspec JSON fails health (got '$out')"
  fi
  if ! printf '%s\n%s\n' "$out" "$err" |
    grep -qE 'Traceback|AttributeError|TypeError'; then
    pass "safe-inputs: nested malformed openspec JSON prints no Python traceback"
  else
    bad "safe-inputs: nested malformed openspec JSON prints no Python traceback (got '$err')"
  fi
}

# Static privacy: compose the drafting privacy case, then prove the real
# worktree and a disposable base fixture carry no tracked `.beads` path and no
# `.beads` directory outside the ignored workspace clone root. The composed
# drafting case owns the out-of-band name/token/key/credential-URL scan and
# never prints the real name.
case_static_privacy() {
  new_isolated_root

  local drafting="$REPO/test/drafting-smoke.sh"
  if [ ! -f "$drafting" ]; then
    bad "static-privacy: test/drafting-smoke.sh exists"
    return 0
  fi
  pass "static-privacy: test/drafting-smoke.sh exists"

  # Compose the drafting scan; it scans the real worktree and inherits any
  # operator-supplied real name without echoing it.
  local out_file="$ROOT/drafting-privacy.out" err_file="$ROOT/drafting-privacy.err"
  local status=0
  if bash "$drafting" static-privacy >"$out_file" 2>"$err_file"; then
    status=0
  else
    status=$?
  fi
  if [ "$status" -eq 0 ]; then
    pass "static-privacy: the drafting privacy scan passes"
  else
    bad "static-privacy: the drafting privacy scan passes (got $status)"
  fi
  if grep -qF 'DRAFTING SMOKE PASSED' "$out_file"; then
    pass "static-privacy: the drafting privacy case ran to completion"
  else
    bad "static-privacy: the drafting privacy case ran to completion"
  fi

  # The real worktree tracks no `.beads` path.
  local tracked
  tracked="$(git -C "$REPO" ls-files | grep -E '(^|/)\.beads(/|$)' || true)"
  if [ -z "$tracked" ]; then
    pass "static-privacy: the real worktree tracks no .beads path"
  else
    bad "static-privacy: the real worktree tracks no .beads path ($tracked)"
  fi

  # A disposable base fixture models the ignored workspace clone root: its
  # `.beads` directory sits under `repos/` and is not a base ledger path.
  make_base_fixture
  printf '/repos/\n' >>"$BASE/.gitignore"
  mkdir -p "$BASE/repos/clone/.beads"
  printf 'ignored workspace clone fixture\n' >"$BASE/repos/clone/.beads/marker"
  tracked="$(git -C "$BASE" ls-files | grep -E '(^|/)\.beads(/|$)' || true)"
  if [ -z "$tracked" ]; then
    pass "static-privacy: the base fixture tracks no .beads path"
  else
    bad "static-privacy: the base fixture tracks no .beads path ($tracked)"
  fi
  if git -C "$BASE" check-ignore -q -- "$BASE/repos/clone/.beads/marker"; then
    pass "static-privacy: the workspace clone root is ignored"
  else
    bad "static-privacy: the workspace clone root is ignored"
  fi
  local stray
  stray="$(find "$BASE" \( -name .git -o -path "$BASE/repos" \) -prune -o \
    -type d -name .beads -print 2>/dev/null)"
  if [ -z "$stray" ]; then
    pass "static-privacy: the base fixture holds no .beads directory outside repos/"
  else
    bad "static-privacy: the base fixture holds no .beads directory outside repos/ ($stray)"
  fi

  # No tracked file hardcodes the scan's synthetic private name.
  local private_name="drafting-$(printf 'synthetic')-sentinel"
  if git -C "$REPO" grep -qF -- "$private_name" -- . 2>/dev/null; then
    bad "static-privacy: the real worktree hardcodes no private name"
  else
    pass "static-privacy: the real worktree hardcodes no private name"
  fi

  # F6: scan every commit in main..HEAD for the real name when it is supplied
  # out of band. A tip-only scan would miss a name that an earlier commit still
  # publishes. The name is never printed.
  local history_name="" history_file="${DRAFTING_REAL_NAME_FILE:-}"
  if [ -n "${DRAFTING_REAL_NAME:-}" ]; then
    history_name="$DRAFTING_REAL_NAME"
  elif [ -n "$history_file" ] && [ -f "$history_file" ] &&
    [ -r "$history_file" ]; then
    IFS= read -r history_name <"$history_file" || true
    history_name="${history_name%$'\r'}"
  fi
  if [ -z "$history_name" ]; then
    pass "static-privacy: history real-name scan skipped without an out-of-band name"
  else
    local history_commit history_leaked=0 history_status=0
    while IFS= read -r history_commit; do
      [ -n "$history_commit" ] || continue
      if git -C "$REPO" grep -qF -- "$history_name" "$history_commit" -- \
        2>/dev/null; then
        history_leaked=1
        break
      else
        history_status=$?
        if [ "$history_status" -gt 1 ]; then
          history_leaked=2
          break
        fi
      fi
    done < <(git -C "$REPO" rev-list main..HEAD 2>/dev/null || true)
    if [ "$history_leaked" -eq 0 ]; then
      pass "static-privacy: no commit in main..HEAD contains the real name"
    elif [ "$history_leaked" -eq 1 ]; then
      bad "static-privacy: a commit in main..HEAD contains the real name"
    else
      bad "static-privacy: the main..HEAD history scan could not run"
    fi
  fi
}

# `beads issue` read/create verbs (task 6.1): the constrained `issue`
# dispatcher maps create/list/show to bd's top-level verbs, validates ids and
# titles, reads issue bodies from stdin via `--body-file -` only, rejects
# redirect and unknown flags with exit 2 before any bd call, reuses the
# store/version/provenance gates, and relays output through the redactor.
case_issue_create() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "issue-create: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "issue-create: .devcontainer/bin/beads exists"

  local out_file="$ROOT/issue-create.out" err_file="$ROOT/issue-create.err"
  local out="" err="" status=0 issue_input=/dev/null
  run_issue() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") <"$issue_input" >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
    err="$(cat "$err_file")"
  }

  # A PATH with the ordinary tools but no bd proves where the flag guard and the
  # bd prerequisite each run.
  local no_bd="$ROOT/no-bd-bin" tool tool_path
  mkdir -p "$no_bd"
  for tool in bash env readlink dirname python3 git sed grep awk cat; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tool_path" ] || continue
    ln -sf -- "$tool_path" "$no_bd/$tool"
  done

  # --help lists the issue dispatcher even with no bd on PATH.
  run_issue env PATH="$no_bd" "$helper" --help
  if [ "$status" -eq 0 ]; then
    pass "issue-create: --help exits 0"
  else
    bad "issue-create: --help exits 0 (got $status)"
  fi
  if printf '%s\n' "$out" |
    grep -qE "^[[:space:]]*beads issue([[:space:]]|$)"; then
    pass "issue-create: --help lists issue"
  else
    bad "issue-create: --help lists issue (got '$out')"
  fi

  # create: exactly one title maps to `bd create <title>` at the store root.
  : >"$FAKE_BD_LOG"
  rm -f -- "$FAKE_BD_STDIN"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue create issue-title
  if [ "$status" -eq 0 ]; then
    pass "issue-create: create exits 0"
  else
    bad "issue-create: create exits 0 (got $status: $err)"
  fi
  if grep -qxF 'argv: create issue-title' "$FAKE_BD_LOG"; then
    pass "issue-create: create maps to bd create with the title"
  else
    bad "issue-create: create maps to bd create with the title (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'create issue-title')" = "cwd: $STORE" ]; then
    pass "issue-create: create runs at the store root"
  else
    bad "issue-create: create runs at the store root (got '$(bd_cwd_for 'create issue-title')')"
  fi
  if printf '%s\n' "$out" | grep -qxF 'fake bd: create'; then
    pass "issue-create: create relays bd output"
  else
    bad "issue-create: create relays bd output (got '$out')"
  fi

  # create with a body, deps, and labels: the body arrives on stdin only and
  # the flags map in a fixed order.
  local body='issue body for bd-6.1 via stdin'
  printf '%s' "$body" >"$ROOT/issue-body"
  issue_input="$ROOT/issue-body"
  : >"$FAKE_BD_LOG"
  rm -f -- "$FAKE_BD_STDIN"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue create second-title \
    --body-file - --deps bd-1 --labels area:smoke
  if [ "$status" -eq 0 ]; then
    pass "issue-create: create with a body, deps, and labels exits 0"
  else
    bad "issue-create: create with a body, deps, and labels exits 0 (got $status: $err)"
  fi
  local expected_create='argv: create second-title --body-file - --deps bd-1 --labels area:smoke'
  if grep -qxF "$expected_create" "$FAKE_BD_LOG"; then
    pass "issue-create: create maps body, deps, and labels"
  else
    bad "issue-create: create maps body, deps, and labels (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ -f "$FAKE_BD_STDIN" ] && [ "$(cat "$FAKE_BD_STDIN")" = "$body" ]; then
    pass "issue-create: create delivers the body on stdin"
  else
    bad "issue-create: create delivers the body on stdin (got '$(cat "$FAKE_BD_STDIN" 2>/dev/null)')"
  fi
  if ! grep '^argv:' "$FAKE_BD_LOG" | grep -qF -- "$body"; then
    pass "issue-create: create never puts the body on argv"
  else
    bad "issue-create: create never puts the body on argv"
  fi
  issue_input=/dev/null

  # list: no positionals, optional --json and --all.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue list --json --all
  if [ "$status" -eq 0 ] && grep -qxF 'argv: list --json --all' "$FAKE_BD_LOG"; then
    pass "issue-create: list maps --json and --all"
  else
    bad "issue-create: list maps --json and --all (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'list --json --all')" = "cwd: $STORE" ]; then
    pass "issue-create: list runs at the store root"
  else
    bad "issue-create: list runs at the store root (got '$(bd_cwd_for 'list --json --all')')"
  fi
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue list
  if [ "$status" -eq 0 ] && grep -qxF 'argv: list' "$FAKE_BD_LOG"; then
    pass "issue-create: list without flags maps to bare bd list"
  else
    bad "issue-create: list without flags maps to bare bd list (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi

  # show: exactly one id, optional --json.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue show bd-7 --json
  if [ "$status" -eq 0 ] && grep -qxF 'argv: show bd-7 --json' "$FAKE_BD_LOG"; then
    pass "issue-create: show maps the id and --json"
  else
    bad "issue-create: show maps the id and --json (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'show bd-7 --json')" = "cwd: $STORE" ]; then
    pass "issue-create: show runs at the store root"
  else
    bad "issue-create: show runs at the store root (got '$(bd_cwd_for 'show bd-7 --json')')"
  fi
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue show bd-7
  if [ "$status" -eq 0 ] && grep -qxF 'argv: show bd-7' "$FAKE_BD_LOG"; then
    pass "issue-create: show without --json maps to bare bd show"
  else
    bad "issue-create: show without --json maps to bare bd show (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi

  # Rejection matrix: redirect flags in both forms, unknown flags, bad arity,
  # empty ids, and leading-dash ids all exit 2 before any bd call.
  assert_usage_error() {
    local label="$1"
    shift
    : >"$FAKE_BD_LOG"
    run_issue env PATH="$FAKE_BIN:$PATH" "$helper" "$@"
    if [ "$status" -eq 2 ]; then
      pass "issue-create: $label exits 2"
    else
      bad "issue-create: $label exits 2 (got $status: $err)"
    fi
    if ! grep -q '^argv:' "$FAKE_BD_LOG"; then
      pass "issue-create: $label runs no bd command"
    else
      bad "issue-create: $label runs no bd command ($(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' '))"
    fi
  }
  assert_usage_error 'a missing issue command' issue
  assert_usage_error 'an unknown issue command' issue frobnicate
  assert_usage_error 'create with no title' issue create
  assert_usage_error 'create with an empty title' issue create ''
  assert_usage_error 'create with a leading-dash title' issue create -x
  assert_usage_error 'create with two titles' issue create one two
  assert_usage_error 'create with a body path' issue create t --body-file body.txt
  assert_usage_error 'create with an unknown flag' issue create t --bogus
  assert_usage_error 'show with no id' issue show
  assert_usage_error 'show with an empty id' issue show ''
  assert_usage_error 'show with a leading-dash id' issue show -x
  assert_usage_error 'show with two ids' issue show bd-1 bd-2
  assert_usage_error 'show with an unknown flag' issue show bd-1 --bogus
  assert_usage_error 'list with a positional' issue list extra
  assert_usage_error 'list with an unknown flag' issue list --bogus
  assert_usage_error 'list --db (space form)' issue list --db ledger.db
  assert_usage_error 'list --db= (equals form)' issue list --db=ledger.db
  assert_usage_error 'list --config (space form)' issue list --config cfg.yaml
  assert_usage_error 'list --config= (equals form)' issue list --config=cfg.yaml
  assert_usage_error 'list --remote (space form)' issue list --remote upstream
  assert_usage_error 'list --remote= (equals form)' issue list --remote=upstream

  # The flag guard runs before the bd prerequisite: a bad flag exits 2 even with
  # no bd on PATH, while a valid verb then exits 1 and names the pinned range.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$no_bd" "$helper" issue list --db ledger.db
  if [ "$status" -eq 2 ]; then
    pass "issue-create: a bad flag exits 2 before the bd prerequisite"
  else
    bad "issue-create: a bad flag exits 2 before the bd prerequisite (got $status: $err)"
  fi
  if [ ! -s "$FAKE_BD_LOG" ]; then
    pass "issue-create: a bad flag with no bd runs nothing"
  else
    bad "issue-create: a bad flag with no bd runs nothing ($(cat "$FAKE_BD_LOG"))"
  fi
  run_issue env PATH="$no_bd" "$helper" issue list
  if [ "$status" -eq 1 ] && printf '%s\n' "$err" | grep -qF '>=1.3.4,<2.0'; then
    pass "issue-create: a valid verb reuses the bd prerequisite"
  else
    bad "issue-create: a valid verb reuses the bd prerequisite (got $status: $err)"
  fi

  # Provenance is reused: a store that is the base checkout exits 3 and runs no
  # issue verb (the version gate may log `version` first).
  mkdir -p "$BASE/.openspec-store"
  printf 'version: 1\nid: base-issue\n' >"$BASE/.openspec-store/store.yaml"
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" FAKE_STORE_ROOT="$BASE" \
    "$helper" issue list
  if [ "$status" -eq 3 ]; then
    pass "issue-create: a base-root store exits 3"
  else
    bad "issue-create: a base-root store exits 3 (got $status: $err)"
  fi
  if ! grep -q '^argv: list' "$FAKE_BD_LOG"; then
    pass "issue-create: a provenance refusal runs no issue verb"
  else
    bad "issue-create: a provenance refusal runs no issue verb ($(cat "$FAKE_BD_LOG"))"
  fi

  # Output goes through the shared redactor on both streams.
  local secret='issue-create-secret-1a2b'
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" \
    FAKE_BD_CREATE_OUT="$(credential_url user "$secret" example.invalid private/issue)" \
    FAKE_BD_CREATE_ERR="token=${secret}" \
    "$helper" issue create redacted-title
  if [ "$status" -eq 0 ]; then
    pass "issue-create: credential-bearing output still exits 0"
  else
    bad "issue-create: credential-bearing output still exits 0 (got $status: $err)"
  fi
  if ! grep -qF -- "$secret" "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED]' "$err_file"; then
    pass "issue-create: create redacts stdout and stderr"
  else
    bad "issue-create: create redacts stdout and stderr (got '$out' / '$err')"
  fi

  # A nonzero bd exit becomes helper exit 1 with its stderr still redacted.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" FAKE_BD_SHOW_STATUS=1 \
    FAKE_BD_SHOW_ERR='show failed: token=fail-secret-show' \
    "$helper" issue show bd-1
  if [ "$status" -eq 1 ]; then
    pass "issue-create: a bd failure becomes exit 1"
  else
    bad "issue-create: a bd failure becomes exit 1 (got $status)"
  fi
  if ! grep -qF -- 'fail-secret-show' "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED]' "$err_file"; then
    pass "issue-create: a bd failure stderr is redacted"
  else
    bad "issue-create: a bd failure stderr is redacted (got '$err')"
  fi
}

# `beads issue` mutation and dependency verbs (task 6.2): update, close, and dep
# map to bd's top-level verbs, require one or more non-empty non-flag ids, read
# bodies from stdin only, reject redirect and unknown flags with exit 2 before
# any bd call, and relay output through the redactor.
case_issue_mutate() {
  new_isolated_root
  make_base_fixture
  make_store_fixture
  make_fake_bin

  local source="$REPO/.devcontainer/bin/beads"
  local helper="$BASE/.devcontainer/bin/beads"
  if [ ! -f "$source" ]; then
    bad "issue-mutate: .devcontainer/bin/beads exists"
    return 0
  fi
  cp -- "$source" "$helper"
  chmod 700 "$helper"
  pass "issue-mutate: .devcontainer/bin/beads exists"

  local out_file="$ROOT/issue-mutate.out" err_file="$ROOT/issue-mutate.err"
  local out="" err="" status=0 issue_input=/dev/null
  run_issue() {
    : >"$out_file"
    : >"$err_file"
    if (cd "$BASE" && "$@") <"$issue_input" >"$out_file" 2>"$err_file"; then
      status=0
    else
      status=$?
    fi
    out="$(cat "$out_file")"
    err="$(cat "$err_file")"
  }

  # The usage lists the mutation and dependency verbs.
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" --help
  if [ "$status" -eq 0 ]; then
    pass "issue-mutate: --help exits 0"
  else
    bad "issue-mutate: --help exits 0 (got $status)"
  fi
  local usage_verb
  for usage_verb in 'issue update' 'issue close' 'issue dep'; do
    if printf '%s\n' "$out" |
      grep -qE "^[[:space:]]*beads $usage_verb([[:space:]]|$)"; then
      pass "issue-mutate: --help lists $usage_verb"
    else
      bad "issue-mutate: --help lists $usage_verb (got '$out')"
    fi
  done

  # update: one or more ids; the body arrives on stdin only; --append-notes and
  # repeated --add-label map in a fixed order after the ids.
  local body='mutation body for bd-6.2 via stdin'
  printf '%s' "$body" >"$ROOT/issue-mutate-body"
  issue_input="$ROOT/issue-mutate-body"
  : >"$FAKE_BD_LOG"
  rm -f -- "$FAKE_BD_STDIN"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue update bd-1 bd-2 \
    --body-file - --append-notes follow-up --add-label area:one \
    --add-label area:two
  if [ "$status" -eq 0 ]; then
    pass "issue-mutate: update exits 0"
  else
    bad "issue-mutate: update exits 0 (got $status: $err)"
  fi
  local expected_update='argv: update bd-1 bd-2 --body-file - --append-notes follow-up --add-label area:one --add-label area:two'
  if grep -qxF "$expected_update" "$FAKE_BD_LOG"; then
    pass "issue-mutate: update maps ids, body, notes, and labels"
  else
    bad "issue-mutate: update maps ids, body, notes, and labels (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ -f "$FAKE_BD_STDIN" ] && [ "$(cat "$FAKE_BD_STDIN")" = "$body" ]; then
    pass "issue-mutate: update delivers the body on stdin"
  else
    bad "issue-mutate: update delivers the body on stdin (got '$(cat "$FAKE_BD_STDIN" 2>/dev/null)')"
  fi
  if ! grep '^argv:' "$FAKE_BD_LOG" | grep -qF -- "$body"; then
    pass "issue-mutate: update never puts the body on argv"
  else
    bad "issue-mutate: update never puts the body on argv"
  fi
  if [ "$(bd_cwd_for 'update bd-1 bd-2 --body-file - --append-notes follow-up --add-label area:one --add-label area:two')" = "cwd: $STORE" ]; then
    pass "issue-mutate: update runs at the store root"
  else
    bad "issue-mutate: update runs at the store root (got '$(bd_cwd_for 'update bd-1 bd-2 --body-file - --append-notes follow-up --add-label area:one --add-label area:two')')"
  fi
  issue_input=/dev/null

  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue update bd-3 \
    --add-label triage
  if [ "$status" -eq 0 ] && grep -qxF 'argv: update bd-3 --add-label triage' "$FAKE_BD_LOG"; then
    pass "issue-mutate: update without a body maps the id and label"
  else
    bad "issue-mutate: update without a body maps the id and label (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi

  # close: one or more ids and repeated --reason values.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue close bd-1 bd-2 \
    --reason done --reason superseded
  if [ "$status" -eq 0 ]; then
    pass "issue-mutate: close exits 0"
  else
    bad "issue-mutate: close exits 0 (got $status: $err)"
  fi
  if grep -qxF 'argv: close bd-1 bd-2 --reason done --reason superseded' "$FAKE_BD_LOG"; then
    pass "issue-mutate: close maps the ids and repeated reasons"
  else
    bad "issue-mutate: close maps the ids and repeated reasons (got '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'close bd-1 bd-2 --reason done --reason superseded')" = "cwd: $STORE" ]; then
    pass "issue-mutate: close runs at the store root"
  else
    bad "issue-mutate: close runs at the store root (got '$(bd_cwd_for 'close bd-1 bd-2 --reason done --reason superseded')')"
  fi

  # dep: add and remove take a child and a parent; list and tree take one id.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue dep add bd-1 bd-2
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dep add bd-1 bd-2' "$FAKE_BD_LOG"; then
    pass "issue-mutate: dep add maps the child and parent"
  else
    bad "issue-mutate: dep add maps the child and parent (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue dep remove bd-1 bd-2
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dep remove bd-1 bd-2' "$FAKE_BD_LOG"; then
    pass "issue-mutate: dep remove maps the child and parent"
  else
    bad "issue-mutate: dep remove maps the child and parent (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue dep list bd-1
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dep list bd-1' "$FAKE_BD_LOG"; then
    pass "issue-mutate: dep list maps the id"
  else
    bad "issue-mutate: dep list maps the id (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" "$helper" issue dep tree bd-1
  if [ "$status" -eq 0 ] && grep -qxF 'argv: dep tree bd-1' "$FAKE_BD_LOG"; then
    pass "issue-mutate: dep tree maps the id"
  else
    bad "issue-mutate: dep tree maps the id (got $status, '$(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' ')')"
  fi
  if [ "$(bd_cwd_for 'dep tree bd-1')" = "cwd: $STORE" ]; then
    pass "issue-mutate: dep runs at the store root"
  else
    bad "issue-mutate: dep runs at the store root (got '$(bd_cwd_for 'dep tree bd-1')')"
  fi

  # Rejection matrix: missing, empty, and leading-dash ids; bad dep arity;
  # redirect and unknown flags; a body path. Every one exits 2 with no bd argv.
  assert_usage_error() {
    local label="$1"
    shift
    : >"$FAKE_BD_LOG"
    run_issue env PATH="$FAKE_BIN:$PATH" "$helper" "$@"
    if [ "$status" -eq 2 ]; then
      pass "issue-mutate: $label exits 2"
    else
      bad "issue-mutate: $label exits 2 (got $status: $err)"
    fi
    if ! grep -q '^argv:' "$FAKE_BD_LOG"; then
      pass "issue-mutate: $label runs no bd command"
    else
      bad "issue-mutate: $label runs no bd command ($(grep '^argv:' "$FAKE_BD_LOG" | tr '\n' ' '))"
    fi
  }
  assert_usage_error 'update with no ids' issue update
  assert_usage_error 'update with an empty id' issue update ''
  assert_usage_error 'update with a leading-dash id' issue update -x
  assert_usage_error 'update with a body path' issue update bd-1 --body-file body.txt
  assert_usage_error 'update with an unknown flag' issue update bd-1 --bogus
  assert_usage_error 'update with a missing append-notes value' issue update bd-1 --append-notes
  assert_usage_error 'update with a missing add-label value' issue update bd-1 --add-label
  assert_usage_error 'close with no ids' issue close
  assert_usage_error 'close with an empty id' issue close ''
  assert_usage_error 'close with a leading-dash id' issue close -x
  assert_usage_error 'close with a missing reason value' issue close bd-1 --reason
  assert_usage_error 'close with an unknown flag' issue close bd-1 --bogus
  assert_usage_error 'dep add with one id' issue dep add bd-1
  assert_usage_error 'dep add with three ids' issue dep add bd-1 bd-2 bd-3
  assert_usage_error 'dep add with an empty id' issue dep add '' bd-2
  assert_usage_error 'dep remove with one id' issue dep remove bd-1
  assert_usage_error 'dep list with no id' issue dep list
  assert_usage_error 'dep list with a leading-dash id' issue dep list -x
  assert_usage_error 'dep tree with two ids' issue dep tree bd-1 bd-2
  assert_usage_error 'dep with no subcommand' issue dep
  assert_usage_error 'dep with an unknown subcommand' issue dep frobnicate
  assert_usage_error 'dep with an unknown flag' issue dep list bd-1 --bogus

  # Redirect flags are refused in both forms for every mutated verb.
  local verb
  for verb in update close; do
    assert_usage_error "$verb --db (space form)" issue "$verb" bd-1 --db ledger.db
    assert_usage_error "$verb --db= (equals form)" issue "$verb" bd-1 --db=ledger.db
    assert_usage_error "$verb --config (space form)" issue "$verb" bd-1 --config cfg.yaml
    assert_usage_error "$verb --config= (equals form)" issue "$verb" bd-1 --config=cfg.yaml
    assert_usage_error "$verb --remote (space form)" issue "$verb" bd-1 --remote upstream
    assert_usage_error "$verb --remote= (equals form)" issue "$verb" bd-1 --remote=upstream
  done
  assert_usage_error 'dep --db (space form)' issue dep list bd-1 --db ledger.db
  assert_usage_error 'dep --db= (equals form)' issue dep list bd-1 --db=ledger.db
  assert_usage_error 'dep --config (space form)' issue dep add bd-1 bd-2 --config cfg.yaml
  assert_usage_error 'dep --config= (equals form)' issue dep add bd-1 bd-2 --config=cfg.yaml
  assert_usage_error 'dep --remote (space form)' issue dep remove bd-1 bd-2 --remote upstream
  assert_usage_error 'dep --remote= (equals form)' issue dep remove bd-1 bd-2 --remote=upstream

  # A nonzero bd exit becomes helper exit 1 with its stderr still redacted.
  : >"$FAKE_BD_LOG"
  run_issue env PATH="$FAKE_BIN:$PATH" FAKE_BD_CLOSE_STATUS=1 \
    FAKE_BD_CLOSE_ERR='close failed: token=fail-secret-close' \
    "$helper" issue close bd-1 --reason done
  if [ "$status" -eq 1 ]; then
    pass "issue-mutate: a bd failure becomes exit 1"
  else
    bad "issue-mutate: a bd failure becomes exit 1 (got $status)"
  fi
  if ! grep -qF -- 'fail-secret-close' "$out_file" "$err_file" &&
    grep -qF -- '[REDACTED]' "$err_file"; then
    pass "issue-mutate: a bd failure stderr is redacted"
  else
    bad "issue-mutate: a bd failure stderr is redacted (got '$err')"
  fi
}

# With no arguments run every authored case; named arguments select cases.
if [ "$#" -eq 0 ]; then
  set -- harness helper version-gate store-resolve no-base-data provenance status ready \
    init init-commit init-failures sync sync-refusals bootstrap doctor safe-inputs \
    static-privacy issue-create issue-mutate
fi

for requested in "$@"; do
  case "$requested" in
    harness) case_harness ;;
    helper) case_helper ;;
    version-gate) case_version_gate ;;
    store-resolve) case_store_resolve ;;
    no-base-data) case_no_base_data ;;
    provenance) case_provenance ;;
    status) case_status ;;
    ready) case_ready ;;
    init) case_init ;;
    init-commit) case_init_commit ;;
    init-failures) case_init_failures ;;
    sync) case_sync ;;
    sync-refusals) case_sync_refusals ;;
    bootstrap) case_bootstrap ;;
    doctor) case_doctor ;;
    safe-inputs) case_safe_inputs ;;
    static-privacy) case_static_privacy ;;
    issue-create) case_issue_create ;;
    issue-mutate) case_issue_mutate ;;
    *)
      printf 'usage: %s [harness|helper|version-gate|store-resolve|no-base-data|provenance|status|ready|init|init-commit|init-failures|sync|sync-refusals|bootstrap|doctor|safe-inputs|static-privacy|issue-create|issue-mutate]\n' "${0##*/}" >&2
      bad "unknown case '$requested'"
      exit 2
      ;;
  esac
done

if [ "$fail" -ne 0 ]; then
  echo "BEADS SMOKE FAILED" >&2
  exit 1
fi
echo "BEADS SMOKE PASSED"
