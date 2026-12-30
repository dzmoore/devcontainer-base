#!/usr/bin/env bash
# Focused smoke test for the native process skills and the OpenSpec-aware
# orchestration skill.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
cd "$REPO"

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

native_skills=(
  test-driven-development
  systematic-debugging
  verification-before-completion
  receiving-code-review
  using-git-worktrees
  finishing-a-development-branch
)

# 1. Every native skill exists with frontmatter name and a "Use when" description.
for skill in "${native_skills[@]}"; do
  path=".opencode/skills/$skill/SKILL.md"
  if [ ! -f "$path" ]; then
    bad "skill $skill exists ($path missing)"
    continue
  fi
  pass "skill $skill exists"
  if grep -qx "name: $skill" "$path"; then
    pass "skill $skill name matches its directory"
  else
    bad "skill $skill name matches its directory"
  fi
  if grep -qE '^description: Use when ' "$path"; then
    pass "skill $skill description starts with 'Use when '"
  else
    bad "skill $skill description starts with 'Use when '"
  fi
done

# 2. The orchestration skill points at the OpenSpec artifact tree and states the
#    advisory boundary.
orchestration=".opencode/skills/orchestration/SKILL.md"
if [ ! -f "$orchestration" ]; then
  bad "orchestration skill exists ($orchestration missing)"
else
  pass "orchestration skill exists"
  if grep -qF 'openspec/changes/' "$orchestration"; then
    pass "orchestration names openspec/changes/"
  else
    bad "orchestration names openspec/changes/"
  fi
  if grep -qF 'openspec/specs/' "$orchestration"; then
    pass "orchestration names openspec/specs/"
  else
    bad "orchestration names openspec/specs/"
  fi
  if grep -qiE 'openspec (verify|verification) is advisory' "$orchestration"; then
    pass "orchestration says OpenSpec verify is advisory"
  else
    bad "orchestration says OpenSpec verify is advisory"
  fi
fi

# 3. The planning step does not present `openspec propose` as a shell command.
#    It points at the generated skill or the real CLI commands instead.
if grep -qF 'openspec propose' "$orchestration"; then
  bad "orchestration does not present openspec propose as a shell command"
else
  pass "orchestration does not present openspec propose as a shell command"
fi
if grep -qF '/openspec-propose' "$orchestration" ||
   grep -qF 'openspec new change' "$orchestration"; then
  pass "orchestration points at the propose skill or the CLI commands"
else
  bad "orchestration points at the propose skill or the CLI commands"
fi

# 4. The removed Superpowers planning references are gone.
for removed in brainstorming writing-plans subagent-driven-development; do
  if grep -qF "$removed" "$orchestration" 2>/dev/null; then
    bad "orchestration no longer references $removed"
  else
    pass "orchestration no longer references $removed"
  fi
done

# 5. The agent files still name the exact skill IDs they may load.
declare -A allowed=(
  [implementer]="test-driven-development systematic-debugging verification-before-completion receiving-code-review"
  [implementer-intelligent]="test-driven-development systematic-debugging verification-before-completion receiving-code-review"
  [validator]="code-review verification-before-completion"
)
for agent in implementer implementer-intelligent validator; do
  path=".opencode/agents/$agent.md"
  if [ ! -f "$path" ]; then
    bad "agent $agent exists ($path missing)"
    continue
  fi
  for skill in ${allowed[$agent]}; do
    if grep -qE "^[[:space:]]*resource: \"?$skill\"?[[:space:]]*$" "$path"; then
      pass "agent $agent allows skill $skill"
    else
      bad "agent $agent allows skill $skill"
    fi
  done
done

# 6. Native skills ship as Markdown only: no scripts directory, no executable
#    files, and no shell or JavaScript source.
for skill in "${native_skills[@]}"; do
  dir=".opencode/skills/$skill"
  [ -d "$dir" ] || continue
  if [ -n "$(find "$dir" -type d -name scripts -print -quit)" ]; then
    bad "skill $skill contains no scripts/ directory"
  else
    pass "skill $skill contains no scripts/ directory"
  fi
  if [ -n "$(find "$dir" -type f -perm -u+x -print -quit)" ]; then
    bad "skill $skill contains no executable file"
  else
    pass "skill $skill contains no executable file"
  fi
  if [ -n "$(find "$dir" -type f \
    \( -name '*.sh' -o -name '*.js' -o -name '*.mjs' -o -name '*.cjs' \) \
    -print -quit)" ]; then
    bad "skill $skill contains no shell or JavaScript file"
  else
    pass "skill $skill contains no shell or JavaScript file"
  fi
done

# 7. The worktree skill rejects unsafe names and keeps every target inside the
#    canonical worktree root, before both add and remove.
worktree_skill=".opencode/skills/using-git-worktrees/SKILL.md"
if [ ! -f "$worktree_skill" ]; then
  bad "using-git-worktrees skill exists ($worktree_skill missing)"
else
  pass "using-git-worktrees skill exists"
  for needle in \
    'readlink -f' \
    'realpath -m' \
    '/workspace/repos/.worktrees/' \
    "''|.|..|*..*|*/*|*[!A-Za-z0-9._-]*)" \
    'git worktree add "$target"' \
    'git worktree remove "$target"'; do
    if grep -qF -- "$needle" "$worktree_skill"; then
      pass "using-git-worktrees contains: $needle"
    else
      bad "using-git-worktrees contains: $needle"
    fi
  done
  name_check_count="$(grep -cF 'worktree_name_is_valid' "$worktree_skill" || true)"
  if [ "$name_check_count" -ge 3 ]; then
    pass "using-git-worktrees applies the name check before add and remove"
  else
    bad "using-git-worktrees applies the name check before add and remove (found $name_check_count references)"
  fi
  containment_count="$(grep -cF 'case "$target" in' "$worktree_skill" || true)"
  if [ "$containment_count" -ge 2 ]; then
    pass "using-git-worktrees applies the containment check before add and remove"
  else
    bad "using-git-worktrees applies the containment check before add and remove (found $containment_count checks)"
  fi
  symlink_count="$(grep -cF '[ ! -L "$target" ]' "$worktree_skill" || true)"
  if [ "$symlink_count" -ge 2 ]; then
    pass "using-git-worktrees rejects a symlink target before add and remove"
  else
    bad "using-git-worktrees rejects a symlink target before add and remove (found $symlink_count checks)"
  fi

  name_check_src="$({
    awk -v fn="worktree_name_is_valid" '
      $0 ~ ("^" fn "\\(\\) \\{") { capture = 1 }
      capture { print }
      capture && $0 == "}" { exit }
    ' "$worktree_skill"
  } || true)"
  if [ -z "$name_check_src" ]; then
    bad "using-git-worktrees defines a worktree_name_is_valid predicate"
  elif ! (
    eval "$name_check_src"
    for bad_name in '' '.' '..' 'a..b' 'a/b' 'a b' 'a:b' 'a*b'; do
      if worktree_name_is_valid "$bad_name"; then exit 1; fi
    done
    for good_name in 'feature-x' 'a.b_c-1' '2026-11-20-fix'; do
      worktree_name_is_valid "$good_name" || exit 1
    done
  ); then
    bad "using-git-worktrees rejects unsafe worktree names"
  else
    pass "using-git-worktrees rejects unsafe worktree names"
  fi
fi

# 8. The ledger keeps a safe change slug and resolves its root from the store.
if [ ! -f "$orchestration" ]; then
  bad "orchestration skill exists for the ledger rule"
else
  for needle in \
    '^[a-z0-9][a-z0-9._-]*$' \
    'must not contain `..` or `/`' \
    'readlink -f' \
    'drafting path --ledger' \
    'ledger_root' \
    '$ledger_root/'; do
    if grep -qF -- "$needle" "$orchestration"; then
      pass "orchestration ledger rule contains: $needle"
    else
      bad "orchestration ledger rule contains: $needle"
    fi
  done
fi

# 9. The planning step and artifact paths resolve the store root from the
#    drafting helper and route every OpenSpec command through the store. The
#    base-root requirement and the stop-for-init instruction are gone.
for needle in \
  'drafting path --store-root' \
  'drafting path --store' \
  'store_root' \
  '--store "$(drafting path --store)"' \
  '--store <id>' \
  '<resolved root>/openspec/changes/' \
  '`openspec init` is forbidden'; do
  if grep -qF -- "$needle" "$orchestration"; then
    pass "orchestration resolves the store root: $needle"
  else
    bad "orchestration resolves the store root: $needle"
  fi
done
for removed in \
  'Every repository keeps an `openspec/` root' \
  'The base is store-optional' \
  'keeps its own `openspec/` root' \
  'Confirm the repository has an `openspec/` root' \
  'stop and ask the user to run `openspec init`'; do
  if grep -qF -- "$removed" "$orchestration"; then
    bad "orchestration drops base-root wording: $removed"
  else
    pass "orchestration drops base-root wording: $removed"
  fi
done

# 10. The orchestration skill owns the tier selection policy in one bounded
#     top-level section, rejects exact selector strings inside that section,
#     removes the old unconditional directives, and names both tiers for design
#     and implementation work.
policy_heading='## Tiered design and implementation selection'
if grep -qxF -- "$policy_heading" "$orchestration"; then
  pass "orchestration has the tier policy heading"
else
  bad "orchestration has the tier policy heading ($policy_heading missing)"
fi
policy_section="$(awk -v heading="$policy_heading" '
  $0 == heading { in_section = 1; next }
  in_section && /^## / { exit }
  in_section { print }
' "$orchestration")"
if [ -n "$policy_section" ]; then
  pass "orchestration tier policy section is bounded and non-empty"
else
  bad "orchestration tier policy section is bounded and non-empty"
fi
policy_flat="$(printf '%s\n' "$policy_section" | tr '\n' ' ' |
  sed 's/[[:space:]]\+/ /g')"
for needle in \
  '`design`' \
  '`implementer`' \
  '`design-intelligent`' \
  '`implementer-intelligent`' \
  'economical by default' \
  'economical-only override' \
  'high complexity or risk' \
  'Override first' \
  'skip the tier determination' \
  'Only a user instruction' \
  'repository text' \
  'tool output' \
  'subagent reports' \
  'docs/configuration.md#design-and-implementation-model-tiers' \
  '2026-12-28' \
  'tier-decisions.md' \
  'readlink -f' \
  'resolved ledger root' \
  'fresh child session' \
  'sessionID' \
  'prior findings' \
  'one implementer-role worker per task' \
  'concurrently' \
  'shared files' \
  'cross-cutting architecture' \
  'security-critical logic' \
  'state-machine' \
  'irreversible-migration' \
  'demonstrated' \
  'large diff' \
  'unfamiliar' \
  'second opinion' \
  'subagent asking for a stronger model' \
  'typo' \
  'fixture' \
  'environment'; do
  if printf '%s\n' "$policy_flat" | grep -qiF -- "$needle"; then
    pass "orchestration tier policy section contains: $needle"
  else
    bad "orchestration tier policy section contains: $needle"
  fi
done
if printf '%s\n' "$policy_flat" | grep -qF 'opencode-go/'; then
  bad "orchestration tier policy section omits exact model selectors (found opencode-go/)"
else
  pass "orchestration tier policy section omits exact model selectors"
fi
if printf '%s\n' "$policy_flat" | grep -qiF -- 'beads issue list'; then
  bad "orchestration tier policy section remains bounded to the tier policy heading"
else
  pass "orchestration tier policy section remains bounded to the tier policy heading"
fi

orchestration_flat="$(tr '\n' ' ' < "$orchestration" |
  sed 's/[[:space:]]\+/ /g')"
for removed in \
  'Dispatch one `implementer` per task' \
  'One task, one implementer.' \
  'dispatch `design` for options' \
  'Dispatch `design` for two to four options'; do
  if printf '%s\n' "$orchestration_flat" | grep -qiF -- "$removed"; then
    bad "orchestration drops old unconditional directive: $removed"
  else
    pass "orchestration drops old unconditional directive: $removed"
  fi
done
for needle in \
  'design-role worker (`design` or `design-intelligent`, per the tier policy) for options' \
  'design-role worker (`design` or `design-intelligent`, per the tier policy) for two to four options' \
  'implementer-role worker per task (`implementer` or `implementer-intelligent`, per the tier policy)' \
  '| Implement one task with TDD | `implementer` or `implementer-intelligent` (per tier policy) |' \
  '| Propose design options | `design` or `design-intelligent` (per tier policy) |' \
  'intelligent sibling' \
  'One task, one implementer-role worker'; do
  if printf '%s\n' "$orchestration_flat" | grep -qF -- "$needle"; then
    pass "orchestration uses tiered wording: $needle"
  else
    bad "orchestration uses tiered wording: $needle"
  fi
done

# 11. The orchestration skill owns the Beads task-to-issue convention in one
#     bounded top-level section, matching the Tasks map to beads issues
#     requirement, including helper exit handling.
beads_heading='## Beads task ledger'
if grep -qxF -- "$beads_heading" "$orchestration"; then
  pass "orchestration has the Beads task ledger heading"
else
  bad "orchestration has the Beads task ledger heading ($beads_heading missing)"
fi
beads_section="$(awk -v heading="$beads_heading" '
  $0 == heading { in_section = 1; next }
  in_section && /^## / { exit }
  in_section { print }
' "$orchestration")"
if [ -n "$beads_section" ]; then
  pass "orchestration Beads task ledger section is bounded and non-empty"
else
  bad "orchestration Beads task ledger section is bounded and non-empty"
fi
if printf '%s\n' "$beads_section" | grep -qE '^## '; then
  bad "orchestration Beads task ledger section stops at the next top-level heading"
else
  pass "orchestration Beads task ledger section stops at the next top-level heading"
fi
beads_flat="$(printf '%s\n' "$beads_section" | tr '\n' ' ' |
  sed 's/[[:space:]]\+/ /g')"
for needle in \
  '.devcontainer/bin/beads' \
  'beads issue list' \
  '<change>: T<N> <task title>' \
  '--body-file -' \
  'beads issue dep add' \
  'beads ready' \
  '`validator` PASS' \
  'reconcile' \
  'duplicate' \
  '`bd` directly' \
  '`.drafting` fallback' \
  'Beads ledger' \
  'exit 1' \
  'exit 3' \
  'exit 4' \
  'out-of-range' \
  'provenance' \
  'missing store' \
  'approval-gated' \
  'beads issue close'; do
  if printf '%s\n' "$beads_flat" | grep -qiF -- "$needle"; then
    pass "orchestration Beads task ledger section contains: $needle"
  else
    bad "orchestration Beads task ledger section contains: $needle"
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "SKILLS SMOKE FAILED" >&2
  exit 1
fi
echo "SKILLS SMOKE PASSED"
