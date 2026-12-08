#!/usr/bin/env bash
# End-to-end smoke test for the OpenSpec workflow in a disposable repository.
#
# Proves the full path the control plane depends on: initialize a project,
# create a change, write the four artifacts, validate strictly, archive the
# change, and confirm the living spec was updated. Everything happens under
# /tmp/opencode so the repository tree is never touched.
set -euo pipefail

WORK_ROOT="/tmp/opencode/openspec-workflow-$$"
CHANGE="sample-change"
CAPABILITY="sample"

# Keep OpenSpec config and data inside the disposable tree, and disable
# telemetry, so the test never reads or writes the caller's global state.
export HOME="$WORK_ROOT/home"
export XDG_CONFIG_HOME="$WORK_ROOT/config"
export XDG_DATA_HOME="$WORK_ROOT/data"
export OPENSPEC_TELEMETRY=0
export DO_NOT_TRACK=1

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

cleanup() {
  rm -rf -- "$WORK_ROOT"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

if ! command -v openspec >/dev/null 2>&1; then
  echo "FAIL: openspec not found on PATH" >&2
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "openspec is on PATH"

if ! command -v git >/dev/null 2>&1; then
  echo "FAIL: git not found on PATH" >&2
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi

mkdir -p /tmp/opencode
rm -rf -- "$WORK_ROOT"
mkdir -p "$WORK_ROOT" "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"
cd "$WORK_ROOT"

git init -q .
git config user.name "OpenSpec Workflow Smoke"
git config user.email "smoke@example.invalid"
pass "created disposable repository at $WORK_ROOT"

if ! init_output="$(openspec init --tools opencode --scope project --profile core --no-animation 2>&1)"; then
  printf '%s\n' "$init_output" >&2
  bad "openspec init --tools opencode --scope project --profile core --no-animation"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "openspec init"

if ! new_output="$(openspec new change "$CHANGE" 2>&1)"; then
  printf '%s\n' "$new_output" >&2
  bad "openspec new change $CHANGE"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "openspec new change $CHANGE"

mkdir -p "openspec/changes/$CHANGE/specs/$CAPABILITY"
cat >"openspec/changes/$CHANGE/proposal.md" <<'EOF'
# Proposal

## Why

Prove the OpenSpec workflow works end to end in a disposable repository.

## What Changes

- Add a `sample` capability with one requirement.

## Capabilities

### New Capabilities

- `sample`: a minimal capability used by the workflow smoke test.

### Modified Capabilities

None.

## Impact

None outside the disposable repository.
EOF

cat >"openspec/changes/$CHANGE/specs/$CAPABILITY/spec.md" <<'EOF'
# Spec Delta

## Purpose

Define one minimal requirement for the workflow smoke test.

## ADDED Requirements

### Requirement: Sample capability reports readiness
The sample capability SHALL report readiness when invoked.

#### Scenario: Readiness is reported
- **WHEN** the sample capability is invoked
- **THEN** it reports readiness.
EOF

cat >"openspec/changes/$CHANGE/design.md" <<'EOF'
# Design

The smoke test uses one capability and one requirement so the archive step can
fold a single delta into the living spec without ambiguity.
EOF

cat >"openspec/changes/$CHANGE/tasks.md" <<'EOF'
# Tasks

## 1. Implement the sample capability

- [x] 1.1 Add the sample requirement and verify the living spec after archive.
EOF
pass "wrote proposal, delta spec, design, and tasks"

if ! validate_output="$(openspec validate "$CHANGE" --strict 2>&1)"; then
  printf '%s\n' "$validate_output" >&2
  bad "openspec validate $CHANGE --strict"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "openspec validate $CHANGE --strict"

if ! archive_output="$(openspec archive "$CHANGE" -y 2>&1)"; then
  printf '%s\n' "$archive_output" >&2
  bad "openspec archive $CHANGE -y"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "openspec archive $CHANGE -y"

living="openspec/specs/$CAPABILITY/spec.md"
if [ -f "$living" ]; then
  pass "living spec exists at $living"
else
  bad "living spec exists at $living"
fi
if [ -f "$living" ] && grep -qF 'Sample capability reports readiness' "$living"; then
  pass "living spec contains the archived requirement"
else
  bad "living spec contains the archived requirement"
fi

archived_dir="$(find openspec/changes/archive -mindepth 1 -maxdepth 1 -type d \
  -name "*-$CHANGE" -print -quit 2>/dev/null || true)"
if [ -n "$archived_dir" ] && [ -d "$archived_dir" ]; then
  pass "change archived under $archived_dir"
else
  bad "change archived under openspec/changes/archive/*-$CHANGE"
fi
if [ -d "openspec/changes/$CHANGE" ]; then
  bad "active change directory removed after archive"
else
  pass "active change directory removed after archive"
fi

# ---------------------------------------------------------------------------
# Production shape: a registered root store plus a nested store under it.
#
# The control plane keeps a container store at the drafting root and one store
# per source repository at stores/<id>. The nested fixture lives under the same
# disposable repository, so the isolated registry keeps the whole case
# hermetic.
# ---------------------------------------------------------------------------
NESTED_ROOT="$WORK_ROOT/container"
NESTED_STORE="$NESTED_ROOT/stores/backend"
NESTED_CHANGE="nested-change"
NESTED_CAPABILITY="nested"

# Register the drafting root itself as the container store.
if ! root_store_output="$(openspec store setup container --path "$NESTED_ROOT" \
  --no-init-git --json 2>&1)"; then
  printf '%s\n' "$root_store_output" >&2
  bad "openspec store setup container --path $NESTED_ROOT"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "registered root store container"

# Register the nested store at stores/backend under the same parent.
if ! nested_store_output="$(openspec store setup backend --path "$NESTED_STORE" \
  --no-init-git --json 2>&1)"; then
  printf '%s\n' "$nested_store_output" >&2
  bad "openspec store setup backend --path $NESTED_STORE"
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
pass "nested store backend registers under stores/backend"

# The registry records both roots as absolute realpaths, and the nested root is
# exactly the realpath of stores/backend.
if registry_check="$(openspec store list --json 2>/dev/null | python3 -c '
import json
import os
import sys

expected = {"container": sys.argv[1], "backend": sys.argv[2]}
try:
    data = json.load(sys.stdin)
except ValueError:
    print("registry is not valid JSON")
    raise SystemExit(1)
by_id = {store.get("id"): store.get("root") or "" for store in data.get("stores", [])}
problems = []
for identifier, want in expected.items():
    root = by_id.get(identifier, "")
    if not root:
        problems.append("%s is not registered" % identifier)
        continue
    if not os.path.isabs(root):
        problems.append("%s root is not absolute: %s" % (identifier, root))
    if os.path.realpath(root) != root:
        problems.append("%s root is not a realpath: %s" % (identifier, root))
    if root != os.path.realpath(want):
        problems.append("%s root %s != %s" % (identifier, root, os.path.realpath(want)))
if problems:
    print("; ".join(problems))
    raise SystemExit(1)
' "$NESTED_ROOT" "$NESTED_STORE" 2>&1)"; then
  pass "registry records the root and nested store roots as absolute realpaths"
else
  bad "registry records the root and nested store roots as absolute realpaths ($registry_check)"
fi

# --store routes creation to the nested store only.
if ! nested_new_output="$(openspec new change "$NESTED_CHANGE" --store backend 2>&1)"; then
  printf '%s\n' "$nested_new_output" >&2
  bad "openspec new change $NESTED_CHANGE --store backend"
else
  pass "openspec new change $NESTED_CHANGE --store backend"
fi

nested_change_dir="$NESTED_STORE/openspec/changes/$NESTED_CHANGE"
if [ -d "$nested_change_dir" ]; then
  pass "change created under the nested store"
else
  bad "change created under the nested store"
fi
if [ ! -e "$NESTED_ROOT/openspec/changes/$NESTED_CHANGE" ]; then
  pass "change not created under the root store"
else
  bad "change not created under the root store"
fi
if [ ! -e "openspec/changes/$NESTED_CHANGE" ]; then
  pass "change not created in the disposable single-store root"
else
  bad "change not created in the disposable single-store root"
fi

mkdir -p "$nested_change_dir/specs/$NESTED_CAPABILITY"
cat >"$nested_change_dir/proposal.md" <<'EOF'
# Proposal

## Why

Prove that a nested OpenSpec store routes every workflow command to itself.

## What Changes

- Add a `nested` capability with one requirement.

## Capabilities

### New Capabilities

- `nested`: a minimal capability used by the nested-store smoke test.

### Modified Capabilities

None.

## Impact

None outside the disposable repository.
EOF

cat >"$nested_change_dir/specs/$NESTED_CAPABILITY/spec.md" <<'EOF'
# Spec Delta

## Purpose

Define one minimal requirement for the nested-store smoke test.

## ADDED Requirements

### Requirement: Nested store reports readiness
The nested store SHALL report readiness when invoked.

#### Scenario: Readiness is reported
- **WHEN** the nested store is invoked
- **THEN** it reports readiness.
EOF

cat >"$nested_change_dir/design.md" <<'EOF'
# Design

The nested store owns one capability so the archive step can prove that the
living spec lands under the nested store root.
EOF

cat >"$nested_change_dir/tasks.md" <<'EOF'
# Tasks

## 1. Prove the nested store contract

- [x] 1.1 Route create, status, validate, and archive through the nested store.
EOF
pass "wrote the nested change artifacts under stores/backend"

# Unscoped resolution from the nested directory finds the nested root, while the
# parent root does not see the nested change.
if ! nested_list="$(cd "$NESTED_STORE" && openspec list 2>&1)"; then
  printf '%s\n' "$nested_list" >&2
  bad "unscoped openspec list from stores/backend"
elif printf '%s\n' "$nested_list" | grep -qF -- "$NESTED_CHANGE"; then
  pass "unscoped openspec list from stores/backend finds the nested change"
else
  bad "unscoped openspec list from stores/backend finds the nested change"
fi
if ! parent_list="$(cd "$NESTED_ROOT" && openspec list 2>&1)"; then
  printf '%s\n' "$parent_list" >&2
  bad "unscoped openspec list from the parent root"
elif printf '%s\n' "$parent_list" | grep -qF -- "$NESTED_CHANGE"; then
  bad "unscoped openspec list from the parent root does not find the nested change"
else
  pass "unscoped openspec list from the parent root does not find the nested change"
fi

# status routes to the nested store and reports the nested root.
if ! nested_status="$(openspec status --change "$NESTED_CHANGE" --store backend 2>&1)"; then
  printf '%s\n' "$nested_status" >&2
  bad "openspec status --change $NESTED_CHANGE --store backend"
elif printf '%s\n' "$nested_status" | grep -qF -- "$NESTED_STORE"; then
  pass "status routes to the nested store root"
else
  bad "status routes to the nested store root"
fi

if ! nested_validate="$(openspec validate "$NESTED_CHANGE" --store backend --strict 2>&1)"; then
  printf '%s\n' "$nested_validate" >&2
  bad "openspec validate $NESTED_CHANGE --store backend --strict"
else
  pass "openspec validate $NESTED_CHANGE --store backend --strict"
fi

if ! nested_archive="$(openspec archive "$NESTED_CHANGE" --store backend -y 2>&1)"; then
  printf '%s\n' "$nested_archive" >&2
  bad "openspec archive $NESTED_CHANGE --store backend -y"
else
  pass "openspec archive $NESTED_CHANGE --store backend -y"
fi

# The living spec appears only in the nested store.
nested_living="$NESTED_STORE/openspec/specs/$NESTED_CAPABILITY/spec.md"
root_living="$NESTED_ROOT/openspec/specs/$NESTED_CAPABILITY/spec.md"
if [ -f "$nested_living" ]; then
  pass "living spec exists in the nested store"
else
  bad "living spec exists in the nested store"
fi
if [ -f "$nested_living" ] && grep -qF 'Nested store reports readiness' "$nested_living"; then
  pass "nested living spec contains the archived requirement"
else
  bad "nested living spec contains the archived requirement"
fi
if [ ! -e "$root_living" ]; then
  pass "living spec is absent from the root store"
else
  bad "living spec is absent from the root store"
fi

# The archive lands under the nested store and leaves neither store's active
# change directory behind.
if find "$NESTED_STORE/openspec/changes/archive" -mindepth 1 -maxdepth 1 \
  -type d -name "*-$NESTED_CHANGE" -print -quit | grep -q .; then
  pass "change archived under the nested store"
else
  bad "change archived under the nested store"
fi
if find "$NESTED_ROOT/openspec/changes/archive" -mindepth 1 -maxdepth 1 \
  -type d -name "*-$NESTED_CHANGE" -print -quit | grep -q .; then
  bad "change not archived under the root store"
else
  pass "change not archived under the root store"
fi
if [ -d "$nested_change_dir" ]; then
  bad "nested active change directory removed after archive"
else
  pass "nested active change directory removed after archive"
fi

if [ "$fail" -ne 0 ]; then
  echo "OPENSPEC WORKFLOW SMOKE FAILED" >&2
  exit 1
fi
echo "OPENSPEC WORKFLOW SMOKE PASSED"
