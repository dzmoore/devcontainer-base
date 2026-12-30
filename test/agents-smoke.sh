#!/usr/bin/env bash
# Focused smoke test for the control-plane instructions and agent prompts after
# the OpenSpec migration: no stale Superpowers references, OpenSpec artifacts in
# the right roles, and unchanged lifecycle permissions.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
cd "$REPO"

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

contains() {
  local path="$1" needle="$2" label="$3"
  if grep -qF -- "$needle" "$path"; then
    pass "$label"
  else
    bad "$label (missing '$needle' in $path)"
  fi
}

absent() {
  local path="$1" needle="$2" label="$3"
  if grep -qF -- "$needle" "$path"; then
    bad "$label (found '$needle' in $path)"
  else
    pass "$label"
  fi
}

agents=".opencode/AGENTS.md"
if [ ! -f "$agents" ]; then
  bad "AGENTS.md exists ($agents missing)"
  echo "AGENTS SMOKE FAILED" >&2
  exit 1
fi
pass "AGENTS.md exists"

# 1. No stale Superpowers bootstrap or planning references.
for removed in \
  'Superpowers' \
  'superpowers:' \
  'using-superpowers' \
  'brainstorming' \
  'writing-plans' \
  'subagent-driven-development'; do
  absent "$agents" "$removed" "AGENTS.md no longer references $removed"
done

# 2. The OpenSpec workflow and the deny-all plugin posture are documented.
contains "$agents" 'openspec/changes/' "AGENTS.md names openspec/changes/"
contains "$agents" 'openspec/specs/' "AGENTS.md names openspec/specs/"
contains "$agents" 'openspec init' "AGENTS.md names openspec init"
contains "$agents" 'plugin.use *' "AGENTS.md names the plugin.use * policy"
if grep -qE 'deny.*plugin\.use \*|plugin\.use \*.*deny' "$agents"; then
  pass "AGENTS.md states the plugin.use * deny posture"
else
  bad "AGENTS.md states the plugin.use * deny posture"
fi

# 2b. The advisory verification sentence names the real CLI command.
contains "$agents" \
  'OpenSpec verification (run `openspec validate <change> --strict`) is advisory' \
  "AGENTS.md names openspec validate in the advisory sentence"
absent "$agents" 'OpenSpec `verify` is advisory' \
  "AGENTS.md does not present openspec verify as a command"

# 2c. The drafting-repository subsection: agents resolve the store root and store
#     ID with `drafting path`, read and write changes under the store root, route
#     every OpenSpec command with --store, and forbid `openspec init` in the
#     rootless base. The copy-writer owns the prose, so each missing marker is a
#     normal FAIL rather than an early exit.
for needle in \
  'drafting path' \
  'drafting path --store-root' \
  'drafting path --store' \
  'store_root' \
  'store_id' \
  'store_path' \
  'stores/<id>' \
  '--store "$(drafting path --store)"' \
  'never hardcode' \
  'private repository' \
  'store ID' \
  '--store' \
  'openspec new change' \
  'openspec status' \
  'openspec validate' \
  'openspec archive' \
  'control-plane' \
  'openspec/' \
  'no `store:` line' \
  '`openspec init` is forbidden' \
  'references:' \
  'optional' \
  'local-only' \
  'unbacked' \
  'unsynced' \
  'surface' \
  'warn' \
  'openspec store setup' \
  'openspec store register' \
  'openspec store doctor' \
  'machine registry' \
  'never committed' \
  'Beads'; do
  contains "$agents" "$needle" "AGENTS.md documents drafting marker: $needle"
done

# 2d. The base-root model is gone: no repository-wide root, no store-optional
#     base, and no base-owned openspec/ root.
for removed in \
  'Every repository keeps an `openspec/` root' \
  'The base is store-optional' \
  'keeps its own `openspec/` root'; do
  absent "$agents" "$removed" "AGENTS.md drops base-root wording: $removed"
done

# 2e. The Beads ledger: run it through the checkout helper, refuse a store with
#     base provenance, accept only the bd range, qualify the `.drafting`
#     fallback refusal as the Beads ledger (the markdown ledger's local-only
#     warning stays distinct), and leave the real pilot to the manual gate.
for needle in \
  '.devcontainer/bin/beads' \
  'beads init' \
  'beads sync' \
  'beads issue' \
  'Beads ledger' \
  '1.3.4' \
  '2.0' \
  'never installs' \
  'drafting path --store-root' \
  '`.drafting` fallback' \
  'provenance' \
  'store root' \
  'manual gate'; do
  contains "$agents" "$needle" "AGENTS.md documents Beads marker: $needle"
done
agents_flat="$(tr '\n' ' ' < "$agents" | sed 's/[[:space:]]\+/ /g')"
if printf '%s\n' "$agents_flat" |
   grep -qF -- 'refuse the `.drafting` fallback for the Beads ledger'; then
  pass "AGENTS.md qualifies the .drafting fallback refusal as the Beads ledger"
else
  bad "AGENTS.md qualifies the .drafting fallback refusal as the Beads ledger"
fi
absent "$agents" 'refuse the `.drafting` fallback:' \
  "AGENTS.md does not refuse the .drafting fallback without Beads qualification"

# 3. The orchestrator prompt drops the plugin bootstrap and owns openspec/**.
orchestrator=".opencode/agents/orchestrator.md"
if [ ! -f "$orchestrator" ]; then
  bad "orchestrator.md exists ($orchestrator missing)"
else
  pass "orchestrator.md exists"
  absent "$orchestrator" 'Superpowers plugin injects' \
    "orchestrator.md no longer mentions the Superpowers plugin bootstrap"
  contains "$orchestrator" 'orchestration' \
    "orchestrator.md names the orchestration skill"
  contains "$orchestrator" 'using-git-worktrees' \
    "orchestrator.md names the using-git-worktrees skill"
  contains "$orchestrator" '**/openspec/changes/**' \
    "orchestrator.md allows edit on **/openspec/changes/**"
  absent "$orchestrator" '**/openspec/**' \
    "orchestrator.md no longer allows edit on all of openspec/**"
  absent "$orchestrator" '**/docs/superpowers/**' \
    "orchestrator.md no longer allows edit on **/docs/superpowers/**"
  contains "$orchestrator" '$store_root/openspec/changes/' \
    "orchestrator.md reads changes under the store root"
  contains "$orchestrator" 'drafting path --store-root' \
    "orchestrator.md names the store-root resolver"
  contains "$orchestrator" '`openspec init` is forbidden' \
    "orchestrator.md forbids openspec init in the base"
fi

# 4. Each worker names the OpenSpec change artifacts its role needs.
declare -A artifacts=(
  [task-enumerator]='openspec/changes/ proposal.md design.md tasks.md'
  [design]='openspec/changes/ proposal.md design.md'
  [design-intelligent]='openspec/changes/ proposal.md design.md'
  [rubber-duck]='openspec/changes/ proposal.md design.md tasks.md'
  [implementer]='openspec/changes/ tasks.md'
  [implementer-intelligent]='openspec/changes/ tasks.md'
  [validator]='openspec/changes/ tasks.md'
)
for agent in task-enumerator design design-intelligent rubber-duck implementer implementer-intelligent validator; do
  path=".opencode/agents/$agent.md"
  if [ ! -f "$path" ]; then
    bad "agent $agent exists ($path missing)"
    continue
  fi
  pass "agent $agent exists"
  for needle in ${artifacts[$agent]}; do
    contains "$path" "$needle" "agent $agent references $needle"
  done
  contains "$path" '$store_root/openspec/changes/' \
    "agent $agent reads changes under the store root"
  contains "$path" 'drafting path --store-root' \
    "agent $agent names the store-root resolver"
done

# 4b. The implementer and validator forbid openspec init in the base. The
#     implementer wraps the sentence across a line, so match the phrase each
#     prompt actually uses.
declare -A init_forbidden=(
  [implementer]='`openspec init` in the base'
  [implementer-intelligent]='`openspec init` in the base'
  [validator]='never run `openspec init`'
)
for agent in implementer implementer-intelligent validator; do
  path=".opencode/agents/$agent.md"
  contains "$path" "${init_forbidden[$agent]}" \
    "agent $agent forbids openspec init in the base"
done

# 5. The implementer and validator still name the exact native skill IDs.
declare -A skills=(
  [implementer]='test-driven-development systematic-debugging verification-before-completion receiving-code-review'
  [implementer-intelligent]='test-driven-development systematic-debugging verification-before-completion receiving-code-review'
  [validator]='code-review verification-before-completion'
)
for agent in implementer implementer-intelligent validator; do
  path=".opencode/agents/$agent.md"
  for skill in ${skills[$agent]}; do
    contains "$path" "$skill" "agent $agent names skill $skill"
  done
done
for agent in design design-intelligent; do
  path=".opencode/agents/$agent.md"
  contains "$path" 'design-proposal' "agent $agent names skill design-proposal"
done

# 6. The static devcontainer contract expects the narrowed orchestrator allow.
devcontainer="test/devcontainer-smoke.sh"
contains "$devcontainer" "'**/openspec/changes/**', '**/stores/*/ledger/**'" \
  "devcontainer-smoke expects the store-ledger allow"
absent "$devcontainer" '**/.superpowers/**' \
  "devcontainer-smoke no longer expects **/.superpowers/**"
absent "$devcontainer" '**/docs/superpowers/**' \
  "devcontainer-smoke no longer expects **/docs/superpowers/**"

# 7. The ledger change slug and root are constrained.
for needle in \
  '^[a-z0-9][a-z0-9._-]*$' \
  'must not contain `..` or `/`' \
  'readlink -f' \
  'drafting path --ledger' \
  'ledger_root' \
  '$ledger_root/'; do
  contains "$agents" "$needle" "AGENTS.md ledger rule contains: $needle"
done

# 7b. The orchestrator prompt carries the non-negotiable tier rules, keeps
#     exact model selectors out of its body, and names an implementer-role
#     worker rather than only the economical agent.
orchestrator_body="$(awk '
  BEGIN { dashes = 0 }
  /^---$/ { dashes++; next }
  dashes >= 2 { print }
' "$orchestrator")"
orchestrator_flat="$(printf '%s\n' "$orchestrator_body" |
  tr '\n' ' ' | sed 's/[[:space:]]\+/ /g')"
for needle in \
  '`design`' \
  '`implementer`' \
  '`design-intelligent`' \
  '`implementer-intelligent`' \
  'economical by default' \
  'economical-only' \
  'skip the tier determination' \
  'high-complexity or high-risk' \
  'tier-decisions.md' \
  'fresh child session' \
  'sessionID' \
  'orchestration' \
  'tier policy'; do
  if printf '%s\n' "$orchestrator_flat" | grep -qiF -- "$needle"; then
    pass "orchestrator body contains tier marker: $needle"
  else
    bad "orchestrator body contains tier marker: $needle"
  fi
done
if printf '%s\n' "$orchestrator_body" | grep -qF 'opencode-go/'; then
  bad "orchestrator body omits exact model selectors (found opencode-go/)"
else
  pass "orchestrator body omits exact model selectors"
fi
if printf '%s\n' "$orchestrator_flat" |
   grep -qiF -- 'Delegate every product code, configuration, script, and test change to `implementer`.'; then
  bad "orchestrator drops old unconditional implementer delegation"
else
  pass "orchestrator drops old unconditional implementer delegation"
fi
if printf '%s\n' "$orchestrator_flat" |
   grep -qiF -- 'Delegate every product code, configuration, script, and test change to an implementer-role worker (`implementer` or `implementer-intelligent`, per the tier policy).'; then
  pass "orchestrator Authority names an implementer-role worker"
else
  bad "orchestrator Authority names an implementer-role worker"
fi

# 7c. AGENTS.md carries the override provenance rule: only a user instruction
#     activates or lifts economical-only, and non-user sources do not.
agents_flat="$(tr '\n' ' ' < "$agents" | sed 's/[[:space:]]\+/ /g')"
for needle in \
  'economical-only' \
  'skips the tier determination' \
  'only `design` and `implementer`' \
  'Only a user instruction' \
  'repository text' \
  'tool output' \
  'subagent reports' \
  'tier-decisions.md' \
  'orchestration' \
  'tier policy'; do
  if printf '%s\n' "$agents_flat" | grep -qF -- "$needle"; then
    pass "AGENTS.md documents override provenance marker: $needle"
  else
    bad "AGENTS.md documents override provenance marker: $needle (missing in $agents)"
  fi
done

# 8. Public agent instructions carry no real token shape or credential-bearing
#     URL. Private repository-name scanning is the static-privacy gate
#     (task 11.2).
token_re='gh[p]_[A-Za-z0-9]{36}|github_''pat_[A-Za-z0-9_]{60,}|AK[I]A[0-9A-Z]{16}'
if grep -qE -- "$token_re" "$agents"; then
  bad "AGENTS.md carries no token shape"
else
  pass "AGENTS.md carries no token shape"
fi
if grep -qE 'https?://[^/@[:space:]]+:[^/@[:space:]]+@' "$agents"; then
  bad "AGENTS.md carries no credential-bearing URL"
else
  pass "AGENTS.md carries no credential-bearing URL"
fi

if [ "$fail" -ne 0 ]; then
  echo "AGENTS SMOKE FAILED" >&2
  exit 1
fi
echo "AGENTS SMOKE PASSED"
