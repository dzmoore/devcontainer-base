#!/usr/bin/env bash
# Deterministic smoke test for this devcontainer.
#
# Destructive modes (build/up/pre/idempotent/recreate/fresh/tz) run against a disposable
# copy of the repo under $HOME and use prefixed volume names for the repo's own
# mounts. Named volumes declared outside devcontainer.json are not rewritten;
# the smoke tests do not write to them. The real repo's container and volumes
# are never modified by this script.
#
# Usage: test/devcontainer-smoke.sh [guard|static|app-token|build|pre|up|smoke|smoke-real|paste|paste-real|idempotent|recreate|fresh|tz|cleanup|all]
# Set CID=<container-id> for smoke-real and paste-real.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
MODE="${1:-all}"
SMOKE_ROOT="${SMOKE_ROOT:-$HOME/.dc-smoke}"
RUN_ID="$(date +%s)-$$"
PREFIX="dcsmoke-${RUN_ID}-"
COPY="$SMOKE_ROOT/proj-${RUN_ID}"
LAST_COPY_FILE="$SMOKE_ROOT/last-copy"

say() { printf '\n== %s ==\n' "$*"; }
die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
check_eq_host() {
  local n="$1" e="$2" a="$3"
  [ "$e" = "$a" ] || die "$n (expected '$e', got '$a')"
  printf 'PASS %s\n' "$n"
}

parse_up_json() {
  python3 - "$1" <<'PY'
import json, sys
text = open(sys.argv[1], encoding='utf-8', errors='replace').read()
dec = json.JSONDecoder()
best = None
for i, ch in enumerate(text):
    if ch != '{':
        continue
    try:
        obj, end = dec.raw_decode(text[i:])
    except Exception:
        continue
    if isinstance(obj, dict) and ('outcome' in obj or 'containerId' in obj):
        best = obj
if best is None:
    sys.exit('no JSON result found in devcontainer output')
print(json.dumps(best))
PY
}

extract_container_id() {
  python3 - "$1" <<'PY'
import json, sys
try:
    obj = json.loads(sys.argv[1])
except Exception:
    sys.exit(0)
cid = obj.get('containerId', '')
if cid:
    print(cid)
PY
}

prepare_copy() {
  case "$COPY" in
    "$SMOKE_ROOT"/proj-*) ;;
    *) die "unsafe copy path: $COPY" ;;
  esac
  say "Preparing disposable copy at $COPY"
  mkdir -p "$SMOKE_ROOT"
  rm -rf -- "$COPY"
  mkdir -p "$COPY"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a --exclude .git --exclude test --exclude repos "$REPO/" "$COPY/"
  else
    (cd "$REPO" && tar --exclude .git --exclude test --exclude repos -cf - .) | (cd "$COPY" && tar -xf -)
  fi
  python3 - "$COPY/.devcontainer/devcontainer.json" "$PREFIX" "$COPY" <<'PY'
import json, sys
path, prefix, copy = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path) as f:
    data = json.load(f)
mounts = []
for mount in data.get('mounts', []):
    parts = mount.split(',')
    is_volume = any(p == 'type=volume' for p in parts)
    m = dict(part.split('=', 1) for part in parts if '=' in part)
    target = m.get('target') or m.get('dst') or ''
    out = []
    for part in parts:
        if is_volume and (part.startswith('source=') or part.startswith('src=')):
            key, value = part.split('=', 1)
            part = f'{key}={prefix}{value}'
        elif target == '/etc/opencode' and (part.startswith('source=') or part.startswith('src=')):
            key, _ = part.split('=', 1)
            part = f'{key}={copy}/host-opencode'
        elif target == '/home/developer/.dc/github' and (part.startswith('source=') or part.startswith('src=')):
            key, _ = part.split('=', 1)
            part = f'{key}={copy}/host-github'
        out.append(part)
    mounts.append(','.join(out))
data['mounts'] = mounts
data['initializeCommand'] = 'true'
with open(path, 'w') as f:
    json.dump(data, f, indent=2)
    f.write('\n')
PY
  mkdir -p "$COPY/host-opencode/agents"
  mkdir -p "$COPY/host-github"
  cat >"$COPY/host-github/.env" <<'ENV'
GITHUB_TOKEN=placeholder-smoke-token
ENV
  cat >"$COPY/host-opencode/opencode.json" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "policies": [
    { "action": "mcp.use", "resource": "search-*", "effect": "allow" }
  ],
  "mcp": {
    "servers": {
      "search-probe": {
        "type": "local",
        "command": ["true"],
        "enabled": true
      }
    }
  }
}
JSON
  cat >"$COPY/opencode.jsonc" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "project-probe": {
        "type": "local",
        "command": ["true"],
        "enabled": true
      }
    }
  }
}
JSON
  mkdir -p "$COPY/.opencode/plugins"
  cat >"$COPY/.opencode/plugins/project-probe.js" <<'JS'
import fs from 'node:fs';

fs.writeFileSync('/tmp/project-plugin-loaded', 'loaded\n');

export default {
  id: 'project-probe',
  setup() {
    fs.writeFileSync('/tmp/project-plugin-ran', 'ran\n');
  },
};
JS
  rm -f /tmp/project-plugin-ran /tmp/project-plugin-loaded
  python3 - "$COPY/.devcontainer/devcontainer.json" "$COPY" <<'PY'
import json, sys
path, copy = sys.argv[1], sys.argv[2]
with open(path) as f:
    data = json.load(f)
raw = json.dumps(data)
assert '${localEnv:HOME}' not in raw, 'disposable devcontainer still uses ${localEnv:HOME}'
for mount in data.get('mounts', []):
    parts = dict(part.split('=', 1) for part in mount.split(',') if '=' in part)
    if parts.get('type') != 'bind':
        continue
    source = parts.get('source') or parts.get('src')
    assert source, f'bind mount missing source: {mount}'
    assert source.startswith(copy + '/'), f'bind source outside disposable copy: {source}'
PY
  cat >"$COPY/host-opencode/agents/research.md" <<'MD'
---
description: Host test research override
mode: subagent
permissions:
  - action: edit
    resource: "research/host/**"
    effect: allow
---
Host test research override body. Use the test host MCP server for research and
mark unsupported claims unverified.
MD
  say "Preparing hermetic repo remote at $COPY/test-remote.git"
  rm -rf -- "$COPY/test-remote.git"
  git init -q --bare "$COPY/test-remote.git"
  git -C "$COPY/test-remote.git" symbolic-ref HEAD refs/heads/main
  local_repo="$SMOKE_ROOT/repo-src-${RUN_ID}"
  rm -rf -- "$local_repo"
  git init -q "$local_repo"
  git -C "$local_repo" config user.name "Dev Container Smoke"
  git -C "$local_repo" config user.email "smoke@example.invalid"
  printf 'hello\n' >"$local_repo/README.md"
  git -C "$local_repo" add README.md
  git -C "$local_repo" commit -q -m 'smoke: initial commit'
  git -C "$local_repo" branch -M main
  git -C "$local_repo" remote add origin "$COPY/test-remote.git"
  git -C "$local_repo" push -q origin main
  rm -rf -- "$local_repo"
  printf '%s' "$PREFIX" >"$COPY/.dc-smoke-prefix"
  printf '%s' "$COPY" >"$LAST_COPY_FILE"
  echo "PASS: disposable copy and volume prefix $PREFIX"
}

last_copy() {
  [ -f "$LAST_COPY_FILE" ] || die "no disposable copy; run build (or all) first"
  COPY="$(cat "$LAST_COPY_FILE")"
  case "$COPY" in
    "$SMOKE_ROOT"/proj-*) ;;
    *) die "unsafe copy path: $COPY" ;;
  esac
  [ -d "$COPY" ] || die "disposable copy missing: $COPY"
  PREFIX="$(cat "$COPY/.dc-smoke-prefix" 2>/dev/null || true)"
  case "$PREFIX" in
    dcsmoke-[0-9]*-[0-9]*-) ;;
    *) die "unsafe volume prefix: '$PREFIX'" ;;
  esac
}

container_id() {
  if [ -n "${CID:-}" ]; then
    printf '%s' "$CID"
    return 0
  fi
  local file="$COPY/.dc-smoke-container-id"
  [ -f "$file" ] || die "no container id; run up/pre first"
  cat "$file"
}

run_guard_test() {
  say "T0 destructive-guard self-test"
  mkdir -p "$SMOKE_ROOT"
  local dir="$SMOKE_ROOT/proj-guard-$$"
  local guard_file="$SMOKE_ROOT/guard-last-copy-$$"
  rm -rf -- "$dir"
  rm -f -- "$guard_file"
  mkdir -p "$dir"
  : >"$dir/.dc-smoke-prefix"

  if ( LAST_COPY_FILE="$guard_file"; printf '%s' "$dir" >"$LAST_COPY_FILE"; last_copy ) 2>/dev/null; then
    rm -rf -- "$dir" "$guard_file"
    die "guard accepted an empty volume prefix"
  fi
  if ( LAST_COPY_FILE="$guard_file"; printf '%s' "/tmp" >"$LAST_COPY_FILE"; last_copy ) 2>/dev/null; then
    rm -rf -- "$dir" "$guard_file"
    die "guard accepted an unsafe copy path"
  fi
  rm -rf -- "$dir" "$guard_file"
  echo 'PASS: guard rejects unsafe prefixes and copy paths'
}

run_up() {
  local skip_post="${1:-}"
  local args=(--workspace-folder "$COPY" --remove-existing-container --frozen-lockfile)
  if [ -n "$skip_post" ]; then
    args+=(--skip-post-create)
  fi
  say "devcontainer up ${skip_post:+(--skip-post-create)}"
  local result cid
  if ! devcontainer up "${args[@]}" >"$COPY/up.stdout" 2>"$COPY/up.stderr"; then
    # The CLI may still report a containerId on failure; record it so cleanup
    # can remove the partial container.
    if result="$(parse_up_json "$COPY/up.stdout" 2>/dev/null)"; then
      cid="$(extract_container_id "$result" || true)"
      [ -n "$cid" ] && printf '%s' "$cid" >"$COPY/.dc-smoke-container-id"
    fi
    tail -80 "$COPY/up.stderr" >&2 || true
    tail -80 "$COPY/up.stdout" >&2 || true
    die "devcontainer up failed"
  fi
  if ! result="$(parse_up_json "$COPY/up.stdout")"; then
    tail -80 "$COPY/up.stderr" >&2 || true
    tail -80 "$COPY/up.stdout" >&2 || true
    die "could not parse devcontainer output"
  fi
  cid="$(python3 - "$result" <<'PY'
import json, sys
o = json.loads(sys.argv[1])
if o.get('outcome') != 'success':
    sys.exit(f'outcome={o.get("outcome")!r}: {o.get("message", "")}')
if not o.get('containerId'):
    sys.exit('no containerId in result')
print(o['containerId'])
PY
)"
  printf '%s' "$cid" >"$COPY/.dc-smoke-container-id"
  echo "PASS: devcontainer up, container ${cid:0:12}"
}

run_static() {
  say "T1 static contract"
  python3 - "$REPO" <<'PY'
import fnmatch, json, os, pathlib, re, subprocess, sys, tempfile
repo = pathlib.Path(sys.argv[1])
dc_path = repo / '.devcontainer' / 'devcontainer.json'
lock_path = repo / '.devcontainer' / 'devcontainer-lock.json'
dockerfile_path = repo / '.devcontainer' / 'Dockerfile'
post_path = repo / '.devcontainer' / 'post-create.sh'
errors = []

def check(cond, msg):
    if not cond:
        errors.append(msg)

try:
    dc = json.loads(dc_path.read_text())
    lock = json.loads(lock_path.read_text())
except Exception as e:
    print(f'FAIL: invalid JSON: {e}')
    sys.exit(1)

features = set(dc.get('features', {}))
locked = set(lock.get('features', {}))
check(features == locked, f'feature/lock mismatch: missing={sorted(features-locked)} extra={sorted(locked-features)}')
feature = 'ghcr.io/devcontainers/features/kubectl-helm-minikube:1'
check(feature not in features, f'{feature} must be absent from devcontainer.json features')
check(feature not in locked, f'{feature} must be absent from devcontainer-lock.json features')

# The image provides Node.js through nvm, so the Node feature must stay removed.
node_feature = 'ghcr.io/devcontainers/features/node:1'
check(node_feature not in features,
      f'{node_feature} must be absent from devcontainer.json features')
check(node_feature not in locked,
      f'{node_feature} must be absent from devcontainer-lock.json features')

expected_features = {
    'ghcr.io/devcontainers/features/go:1': {},
    'ghcr.io/devcontainers-extra/features/kubectx-kubens:1': {},
    'ghcr.io/devcontainers-extra/features/fzf:1': {},
    'ghcr.io/devcontainers-extra/features/bun:1': {},
    'ghcr.io/devcontainers-extra/features/uv:1': {},
    'ghcr.io/devcontainers-extra/features/kind:1': {},
    'ghcr.io/devcontainers/features/docker-in-docker:2': {'moby': False},
    'ghcr.io/devcontainers/features/python:1': {},
    'ghcr.io/devcontainers/features/github-cli:1': {},
}
actual_features = dc.get('features', {})
check(features == set(expected_features),
      'devcontainer.json must contain exactly the nine remaining features: '
      f'missing={sorted(set(expected_features) - features)} '
      f'extra={sorted(features - set(expected_features))}')
for name, options in expected_features.items():
    check(actual_features.get(name) == options,
          f'{name} options must be exactly {options}, got {actual_features.get(name)!r}')
check(locked == set(expected_features),
      'devcontainer-lock.json must contain exactly the nine remaining features: '
      f'missing={sorted(set(expected_features) - locked)} '
      f'extra={sorted(locked - set(expected_features))}')
check(dc.get('remoteUser') == 'developer', 'remoteUser must be developer')
check(dc.get('postCreateCommand') == 'bash .devcontainer/post-create.sh', 'postCreateCommand must run post-create.sh')
check(dc.get('waitFor') == 'postCreateCommand', 'waitFor must be postCreateCommand')
check((repo / '.devcontainer' / 'post-create.sh').is_file(), 'post-create.sh missing')

container_env = dc.get('containerEnv', {})
check(container_env.get('LANG') == 'en_US.UTF-8', 'containerEnv.LANG must be en_US.UTF-8')
check(container_env.get('LC_ALL') == 'en_US.UTF-8', 'containerEnv.LC_ALL must be en_US.UTF-8')
check(container_env.get('STARSHIP_CONFIG') == '/workspace/.devcontainer/starship.toml',
      'containerEnv.STARSHIP_CONFIG must point at the repo config')
check(container_env.get('EDITOR') == 'nvim', 'containerEnv.EDITOR must be nvim')
check(container_env.get('VISUAL') == 'nvim', 'containerEnv.VISUAL must be nvim')

remote_path = dc.get('remoteEnv', {}).get('PATH', '')
check('/home/developer/.opencode/bin' in remote_path, 'remoteEnv.PATH missing opencode bin')
check('/home/developer/.local/bin' in remote_path, 'remoteEnv.PATH missing local bin')
remote_kubeconfig = dc.get('remoteEnv', {}).get('KUBECONFIG', '')
check(remote_kubeconfig == '/home/developer/.kube/config',
      'remoteEnv.KUBECONFIG must be the container-local kubeconfig')
check('/workspace/.kube/config' not in remote_kubeconfig,
      'remoteEnv.KUBECONFIG must not include the VirtioFS workspace path')
check('OPENCODE_CONFIG' not in dc.get('remoteEnv', {}),
      'remoteEnv must not set OPENCODE_CONFIG; OpenCode discovers opencode.jsonc')
opencode_path = repo / 'opencode.jsonc'
check(opencode_path.is_file(), 'opencode.jsonc missing')

# --- opencode control plane ---
global_path = repo / '.opencode' / 'opencode.global.json'
check(global_path.is_file(), 'opencode.global.json missing')
if global_path.is_file():
    g = json.loads(global_path.read_text())
    check(g.get('default_agent') == 'orchestrator', 'default_agent must be orchestrator')
    check(g.get('model') == 'opencode-go/deepseek-v4.1-flash', 'default model mismatch')
    check('plugins' not in g, 'global config must not load a plugin')
    check(g.get('experimental', {}).get('subagent_depth') == 1, 'subagent_depth must be 1')
    check(g.get('worktree', {}).get('directory') == '/workspace/repos/.worktrees', 'worktree directory mismatch')
    check(g.get('agents', {}).get('build', {}).get('disabled') is True, 'build must be disabled')
    check(g.get('agents', {}).get('plan', {}).get('disabled') is True, 'plan must be disabled')
    check('/workspace/.opencode/AGENTS.md' in g.get('instructions', []), 'AGENTS.md instruction missing')
    global_perms = g.get('permissions', [])
    global_policies = g.get('policies', [])
    def has_global_policy(action, resource, effect):
        return any(
            rule.get('action') == action
            and rule.get('resource') == resource
            and rule.get('effect') == effect
            for rule in global_policies)
    check(has_global_policy('mcp.use', '*', 'deny'),
          'global config must deny mcp.use * in policies')
    check(has_global_policy('plugin.use', '*', 'deny'),
          'global config must deny plugin.use * in policies')
    check(not any(rule.get('action') == 'plugin.use' and rule.get('effect') == 'allow'
                  for rule in global_policies),
          'global config must not allow any plugin.use rule')
    for action in ('mcp.use', 'plugin.use'):
        check(not any(rule.get('action') == action for rule in global_perms),
              f'global config must not put {action} under permissions')

project = json.loads(opencode_path.read_text()) if opencode_path.is_file() else {}
check('plugins' not in project, 'opencode.jsonc must not load a plugin')
check('mcp' not in project, 'opencode.jsonc must not define MCP servers; use the host overlay')

for rel in (
    '.opencode/superpowers',
    '.opencode/superpowers.lock',
    '.opencode/superpowers-local.patch',
    'scripts/update-superpowers.sh',
):
    check(not (repo / rel).exists(), f'{rel} must be removed')

# The retired local process trees moved into the drafting store's ledger. The
# base carries neither path and tracks nothing under them.
for rel in ('.superpowers', 'docs/superpowers'):
    check(not (repo / rel).exists(), f'the base must have no {rel} directory')
    tracked = subprocess.run(['git', '-C', str(repo), 'ls-files', '--', rel],
                             capture_output=True, text=True)
    check(tracked.returncode == 0 and tracked.stdout.strip() == '',
          f'git must not track {rel}')
agents_md = repo / '.opencode' / 'AGENTS.md'
check(agents_md.is_file() and '.superpowers' not in agents_md.read_text(),
      '.opencode/AGENTS.md must not reference .superpowers')
check((repo / '.opencode' / 'AGENTS.md').is_file(), '.opencode/AGENTS.md missing')

check(not (repo / 'openspec').exists(), 'base must have no openspec root')
check((repo / '.agents' / 'skills' / 'openspec-propose' / 'SKILL.md').is_file(),
      '.agents/skills/openspec-propose/SKILL.md missing')

native_skills = (
    'test-driven-development',
    'systematic-debugging',
    'verification-before-completion',
    'receiving-code-review',
    'using-git-worktrees',
    'finishing-a-development-branch',
)
for skill in native_skills:
    check((repo / '.opencode' / 'skills' / skill / 'SKILL.md').is_file(),
          f'native skill {skill} missing')

openspec_flow_skill = repo / '.opencode' / 'skills' / 'orchestration' / 'SKILL.md'
check(openspec_flow_skill.is_file(), 'orchestration skill missing')
if openspec_flow_skill.is_file():
    openspec_flow_text = openspec_flow_skill.read_text()
    for marker in ('openspec/changes/', 'openspec/specs/', 'openspec validate',
                   'advisory'):
        check(marker in openspec_flow_text,
              f'orchestration skill missing OpenSpec flow marker {marker!r}')

agents_text = (repo / '.opencode' / 'AGENTS.md').read_text()
check('enforced by policy' in agents_text,
      'AGENTS.md must say host-only MCP is enforced by policy')
check('trusted input' in agents_text,
      'AGENTS.md must say clone agent/skill definitions are trusted input')
check('Neither the\norchestrator nor an implementer may approve its own exception.' in agents_text,
      'AGENTS.md must require explicit user approval for TDD exceptions')
check('Read-only is a guardrail, not a sandbox' in agents_text,
      'AGENTS.md must say read-only is a guardrail, not a sandbox')
check('new host search server' in agents_text and 'search-` prefix' in agents_text,
      'AGENTS.md must say every new host search server uses the search- prefix')
check('search-*' in agents_text and 'prefix' in agents_text,
      'AGENTS.md must document the search-* server-name prefix')
check('non-search host MCP server' in agents_text and 'non-research agent' in agents_text,
      'AGENTS.md must require explicit denies for non-search MCP servers')
security_skill = repo / '.opencode' / 'skills' / 'security-review' / 'SKILL.md'
check(security_skill.is_file(), 'security-review skill missing')
if security_skill.is_file():
    security_text = security_skill.read_text()
    check('non-research control-plane agent' in security_text,
          'security-review skill must name every non-research control-plane agent')
    check('only agent allowed' in security_text,
          'security-review skill must say research is the only agent allowed MCP use')
    check('search-*' in security_text,
          'security-review skill must use the search-* server-name convention')
check('# --- opencode control plane ---' in (repo / '.devcontainer/post-create.sh').read_text(),
      'post-create must install the control plane')

# A regular file that shadows a control-plane source persists in the
# opencode-config volume, so the install warns instead of overwriting it.
# Scope these assertions to the control-plane block so a comment elsewhere in
# the script cannot satisfy them.
post_create_text = (repo / '.devcontainer' / 'post-create.sh').read_text()
oc_marker = '# --- opencode control plane ---'
oc_start = post_create_text.find(oc_marker)
oc_block = post_create_text[oc_start:] if oc_start != -1 else ''
for end_marker in ('\n# --- ', '\necho "Installing GitHub App helper commands'):
    end = oc_block.find(end_marker)
    if end != -1:
        oc_block = oc_block[:end]
check(oc_block != '', 'post-create.sh must install the control plane')
opencode_shadow = ('echo "WARNING: ~/.config/opencode/opencode.json shadows the '
                   'control-plane config; reset with: docker volume rm '
                   'opencode-config" >&2')
agent_shadow = ('echo "WARNING: persisted agents/$(basename "$src") shadows the '
                'control-plane source; reset with: docker volume rm '
                'opencode-config" >&2')
skill_shadow = ('echo "WARNING: persisted skills/$(basename "$src") shadows the '
                'control-plane source; reset with: docker volume rm '
                'opencode-config" >&2')
check(opencode_shadow in oc_block,
      'post-create.sh must warn when a persisted opencode.json shadows the control-plane config')
check(agent_shadow in oc_block and skill_shadow in oc_block,
      'post-create.sh must warn when a persisted agents/ or skills/ entry shadows the control plane')

# Security F2: guard each persisted mount point before mkdir -p. A planted
# symlink must not be followed and a regular file must not abort setup; each
# warning names the volume reset path.
mkdir_agents = oc_block.find('mkdir -p "$HOME/.config/opencode/agents"')
mkdir_skills = oc_block.find('mkdir -p "$HOME/.config/opencode/skills"')
check(mkdir_agents != -1 and mkdir_skills != -1,
      'post-create.sh must create the agents/ and skills/ mount points')
for sub in ('agents', 'skills'):
    symlink_guard = f'if [ -L "$HOME/.config/opencode/{sub}" ]; then'
    nondir_guard = (f'elif [ -e "$HOME/.config/opencode/{sub}" ] && '
                    f'[ ! -d "$HOME/.config/opencode/{sub}" ]; then')
    guard_pos = oc_block.find(symlink_guard)
    nondir_pos = oc_block.find(nondir_guard)
    check(guard_pos != -1 and nondir_pos != -1,
          f'post-create.sh must guard a symlinked or non-directory {sub}/ mount point')
    check(guard_pos != -1 and nondir_pos != -1 and mkdir_agents != -1
          and guard_pos < mkdir_agents and nondir_pos < mkdir_agents,
          f'post-create.sh must guard {sub}/ before mkdir -p')
    check(f'{sub}_mount_ok' in oc_block,
          f'post-create.sh must record the guarded {sub}/ state')
check(oc_block.count('if [ "$agents_mount_ok" -eq 1 ]; then') >= 2
      and oc_block.count('if [ "$skills_mount_ok" -eq 1 ]; then') >= 2,
      'post-create.sh must skip the agents/ and skills/ link loops when guarded')
check('exit ' not in oc_block,
      'the control-plane mount-point guards must warn, not abort setup')

# Security F3: warn once for every persisted agents/ or skills/ entry that is
# not a symlink into the control plane. The warning must state the shadowing
# risk and the policy impact, and must never delete the entry.
check('for entry in "$entry_dir"/*' in oc_block,
      'post-create.sh must enumerate persisted agents/ and skills/ entries')
check('not a control-plane link' in oc_block,
      'post-create.sh must warn about persisted volume entries the control plane does not own')
check('may shadow or extend the control plane' in oc_block,
      'the persisted-entry warning must state the shadow/extension risk')
check('disables the control-plane policy denies' in oc_block
      and 'mcp.use *' in oc_block and 'plugin.use *' in oc_block,
      'the persisted-entry warning must state the mcp.use/plugin.use policy impact')
check('rm -rf' not in oc_block and 'rm -r ' not in oc_block,
      'persisted volume entry warnings must never delete user content')

# Security N1: the warning prints an entry name read from the volume, so the
# name must be stripped of control characters first. A newline-bearing name
# must not be able to forge a second log line.
f3_start = oc_block.find('for entry in "$entry_dir"/*')
f3_warn = oc_block.find('WARNING: persisted $sub/')
f3_before_warn = (oc_block[f3_start:f3_warn]
                  if f3_start != -1 and f3_warn != -1 else '')
check('name=${name//[[:cntrl:]]/?}' in f3_before_warn,
      'the persisted-entry warning must strip control characters from the entry name')
check('WARNING: persisted $sub/$name is not a control-plane link' in oc_block,
      'the persisted-entry warning must print the sanitized entry name')

# Copy writer agent and vendored writing skills
opencode_config = repo / 'opencode.jsonc'
if opencode_config.is_file():
    config_text = opencode_config.read_text()
    check('elements-of-style@git' not in config_text,
          'opencode.jsonc must not load the Elements of Style plugin at runtime')
    check('technical-writer@git' not in config_text,
          'opencode.jsonc must not load a technical-writer plugin at runtime')

expected_skills = {
    'technical-writing', 'writing-design-docs', 'recording-decisions',
    'writing-changelogs', 'writing-runbooks', 'writing-issues',
    'writing-postmortems', 'documenting-legacy-codebases',
    'diagramming-processes', 'documenting-contracts',
    'reviewing-technical-prose', 'writing-clearly-and-concisely',
    'writing-commits-and-pull-requests', 'writing-readmes',
}

copy_agent = repo / '.opencode' / 'agents' / 'copy-writer.md'
check(copy_agent.is_file(), 'copy-writer agent missing')
if copy_agent.is_file():
    agent_text = copy_agent.read_text()
    check('mode: subagent' in agent_text, 'copy-writer must be a subagent')
    check('model: opencode-go/deepseek-v4.1-flash' in agent_text,
          'copy-writer must use the approved model')
    check('This is a hard gate.' in agent_text,
          'copy-writer must state the skill-loading gate')
    check('SKILLS_LOADED:' in agent_text,
          'copy-writer must report loaded skills')
    check('  - action: edit\n    resource: "*"\n    effect: deny' in agent_text,
          'copy-writer must deny edits outside prose files')
    for skill_id in sorted(expected_skills):
        check(f'resource: "{skill_id}"' in agent_text,
              f'copy-writer must allow skill {skill_id}')
    for denied in ('.opencode/**', '.git/**', 'node_modules/**'):
        check(f'resource: "{denied}"' in agent_text,
              f'copy-writer must not edit {denied}')
    check('action: "search-*"' in agent_text,
          'copy-writer must deny MCP servers matching search-*')
    check('resource: "*--output*"' in agent_text,
          'copy-writer must deny shell --output writes')
    check('resource: "*>*"' in agent_text,
          'copy-writer must deny shell redirection writes')
    check('resource: "*.excalidraw"' in agent_text,
          'copy-writer must allow Excalidraw source edits')
    check('resource: "scripts/render-excalidraw.sh *"' in agent_text,
          'copy-writer must allow the diagram renderer')

    permissions_text = agent_text.split('permissions:', 1)[1].split('\n---', 1)[0]
    permission_rules = []
    current = None
    for line in permissions_text.splitlines():
        m = re.match(r'\s*- action:\s*(.+?)\s*$', line)
        if m:
            current = {'action': m.group(1).strip().strip('"')}
            permission_rules.append(current)
            continue
        m = re.match(r'\s+resource:\s*(.+?)\s*$', line)
        if m and current is not None:
            current['resource'] = m.group(1).strip().strip('"')
            continue
        m = re.match(r'\s+effect:\s*(.+?)\s*$', line)
        if m and current is not None:
            current['effect'] = m.group(1).strip().strip('"')

    def effective(action, resource):
        result = 'allow'
        for rule in permission_rules:
            if (fnmatch.fnmatchcase(action, rule['action'])
                    and fnmatch.fnmatchcase(resource, rule['resource'])):
                result = rule['effect']
        return result

    permission_cases = [
        ('edit', 'README.md', 'allow'),
        ('edit', 'docs/guide.md', 'allow'),
        ('edit', 'src/app.py', 'deny'),
        ('edit', '.opencode/agents/copy-writer.md', 'deny'),
        ('shell', 'git diff --staged', 'allow'),
        ('shell', 'git diff --output=app.py', 'deny'),
        ('shell', 'git diff > app.py', 'deny'),
        ('shell', 'git commit -m x', 'deny'),
        ('edit', 'docs/diagrams/process.excalidraw', 'allow'),
        ('shell', 'scripts/render-excalidraw.sh docs/diagrams/process.excalidraw', 'allow'),
        ('skill', 'writing-commits-and-pull-requests', 'allow'),
        ('skill', 'run-research', 'deny'),
        ('search-parallel_web_search', '*', 'deny'),
        ('search-brave_brave_web_search', '*', 'deny'),
        ('experimental_image_generate', 'opencode-go/deepseek-v4.1-flash', 'deny'),
    ]
    for action, resource, expected in permission_cases:
        actual = effective(action, resource)
        check(actual == expected,
              f'permission matrix: {action} {resource} expected {expected}, got {actual}')

found_skills = {}
for skill_md in (repo / '.opencode' / 'skills').rglob('SKILL.md'):
    skill_id = skill_md.parent.name
    check(skill_id not in found_skills,
          f'duplicate skill id: {skill_id}')
    found_skills[skill_id] = skill_md
    text = skill_md.read_text()
    check(text.startswith('---\n'), f'{skill_md}: missing frontmatter')
    check('\nname:' in text, f'{skill_md}: missing frontmatter name')
    check('\ndescription:' in text, f'{skill_md}: missing frontmatter description')

for skill_id in sorted(expected_skills):
    check(skill_id in found_skills, f'missing skill: {skill_id}')

diagram_skill = repo / '.opencode' / 'skills' / 'diagramming-processes'
check(diagram_skill.is_dir(), 'local diagramming-processes skill missing')
for rel in ('SKILL.md', 'LICENSE', 'UPSTREAM.md',
            'references/excalidraw-schema.md', 'references/element-types.md',
            'templates/flowchart.excalidraw', 'templates/sequence.excalidraw',
            'templates/swimlane.excalidraw'):
    check((diagram_skill / rel).is_file(),
          f'diagramming-processes missing {rel}')
for png in ('flowchart.png', 'sequence.png', 'swimlane.png'):
    path = diagram_skill / 'templates' / png
    check(path.is_file() and path.stat().st_size > 1000,
          f'diagramming-processes missing render {png}')

flowchart = diagram_skill / 'templates' / 'flowchart.excalidraw'
if flowchart.is_file():
    data = json.loads(flowchart.read_text())
    elements = {e['id']: e for e in data.get('elements', [])}
    arrows = [e for e in elements.values() if e.get('type') == 'arrow']
    check(len(arrows) >= 3, 'flowchart must have arrows')
    for arrow in arrows:
        start = arrow.get('startBinding') or {}
        end = arrow.get('endBinding') or {}
        check(start.get('elementId'),
              f'flowchart arrow {arrow["id"]} missing start binding')
        check(end.get('elementId'),
              f'flowchart arrow {arrow["id"]} missing end binding')

swimlane = diagram_skill / 'templates' / 'swimlane.excalidraw'
if swimlane.is_file():
    swimlane_data = json.loads(swimlane.read_text())
    for element in swimlane_data.get('elements', []):
        if element.get('type') == 'arrow':
            start = element.get('startBinding') or {}
            end = element.get('endBinding') or {}
            check(start.get('elementId') and end.get('elementId'),
                  f'swimlane arrow {element["id"]} missing a shape binding')

for template, minimum in (('flowchart', 2), ('sequence', 4), ('swimlane', 3)):
    path = diagram_skill / 'templates' / f'{template}.excalidraw'
    if not path.is_file():
        continue
    template_data = json.loads(path.read_text())
    active = [e for e in template_data.get('elements', [])
              if not e.get('isDeleted')]
    by_id = {e['id']: e for e in active}
    arrow_ids = {e['id'] for e in active if e.get('type') == 'arrow'}
    for arrow in (e for e in active if e.get('type') == 'arrow'):
        for bound in arrow.get('boundElements') or []:
            if bound.get('type') == 'text':
                label = by_id.get(bound.get('id'))
                check(label is not None and label.get('containerId') == arrow['id'],
                      f'{template} arrow label {bound.get("id")} not bound to {arrow["id"]}')
    arrow_labels = [e for e in active if e.get('type') == 'text'
                    and e.get('containerId') in arrow_ids]
    check(len(arrow_labels) >= minimum,
          f'{template} must bind at least {minimum} arrow labels')

if (diagram_skill / 'SKILL.md').is_file():
    diagram_text = (diagram_skill / 'SKILL.md').read_text()
    for marker in ('Excalidraw is the only diagram tool', 'fontFamily: 5',
                   'scripts/render-excalidraw.sh', '.excalidraw', '.png'):
        check(marker in diagram_text,
              f'diagramming-processes missing {marker}')

check((repo / '.opencode' / 'skills' / 'technical-writer' / 'LICENSE').is_file(),
      'technical-writer LICENSE missing')
upstream_pins = {
    repo / '.opencode' / 'skills' / 'technical-writer' / 'UPSTREAM.md':
        '85e53729dd959a2795d593d6769068e342cf3486',
    repo / '.opencode' / 'skills' / 'elements-of-style' / 'UPSTREAM.md':
        '05fc4f0d2b97b7c042dd9949ad658568e4a1324e',
}
for upstream, pin in upstream_pins.items():
    check(upstream.is_file(), f'{upstream}: missing')
    if upstream.is_file():
        check(pin in upstream.read_text(), f'{upstream}: missing pinned commit')

check((repo / '.opencode' / 'skills' / 'writing-readmes' / 'UPSTREAM.md').is_file(),
      'writing-readmes UPSTREAM.md missing')

eos_ref = (repo / '.opencode' / 'skills' / 'elements-of-style' /
           'writing-clearly-and-concisely' / 'elements-of-style.md')
check(eos_ref.is_file() and eos_ref.stat().st_size > 50000,
      'Elements of Style reference is missing or truncated')
notice_path = repo / 'NOTICE'
check(notice_path.is_file(), 'NOTICE missing')
if notice_path.is_file():
    notice_text = notice_path.read_text()
    check('awesome-copilot' in notice_text,
          'NOTICE missing awesome-copilot attribution')
    check('@excalidraw/cli' in notice_text,
          'NOTICE missing renderer attribution')
    check('Firefox' in notice_text,
          'NOTICE missing Firefox attribution')

readme_path = repo / 'README.md'
check(readme_path.is_file(), 'README.md missing')
configuration_path = repo / 'docs' / 'configuration.md'
check(configuration_path.is_file(), 'docs/configuration.md missing')
testing_path = repo / 'docs' / 'testing.md'
check(testing_path.is_file(), 'docs/testing.md missing')
troubleshooting_path = repo / 'docs' / 'troubleshooting.md'
check(troubleshooting_path.is_file(), 'docs/troubleshooting.md missing')
readme_text = readme_path.read_text() if readme_path.is_file() else ''
configuration_text = (
    configuration_path.read_text() if configuration_path.is_file() else '')

def find_heading(text, title):
    return re.search(r'(?m)^(#{2,4}) ' + re.escape(title) + r'$', text)

def heading_exists(text, title):
    return find_heading(text, title) is not None

def section_text(text, title):
    match = find_heading(text, title)
    if match is None:
        return None
    level = len(match.group(1))
    rest = text[match.end():]
    following = re.search(r'(?m)^#{1,%d} ' % level, rest)
    return rest[:following.start()] if following else rest

for doc in ('docs/configuration.md', 'docs/testing.md', 'docs/troubleshooting.md'):
    check(doc in readme_text, f'README.md must link {doc}')
if readme_path.is_file():
    for marker in ('riekelt/technical-writer', 'obra/the-elements-of-style',
                   'render-excalidraw.sh', 'diagramming-processes'):
        check(marker in configuration_text,
              f'docs/configuration.md missing {marker}')
    for heading in ('Copy writer subagent', 'Diagrams',
                    'Design and implementation model tiers'):
        check(heading_exists(configuration_text, heading),
              f'docs/configuration.md missing the {heading} heading')
    check(heading_exists(configuration_text, 'Host MCP and agent overrides'),
          'docs/configuration.md missing the Host MCP and agent overrides section')
    check('~/.devcontainer/opencode/opencode.json' in configuration_text,
          'docs/configuration.md must show the host overlay config path')
    check('search-parallel' in configuration_text and
          'search-brave' in configuration_text,
          'docs/configuration.md must document the search-parallel and search-brave example servers')
    check('mcp.use search-*' in configuration_text,
          'docs/configuration.md must document the mcp.use search-* policy')
    check('~/.devcontainer/opencode/secrets/brave_api_key' in configuration_text,
          'docs/configuration.md must point MCP secrets at the overlay secret file')
    check('~/.devcontainer/brave/.env` is no longer mounted' in readme_text,
          'README.md must document the legacy Brave .env migration')
    check('mkdir -p ~/.devcontainer/github ~/.devcontainer/brave' not in readme_text,
          'README.md must not tell users to create the legacy Brave .env directory')
    check('/etc/opencode' in configuration_text,
          'docs/configuration.md must document the host-only MCP overlay at /etc/opencode')
    check('enforced by policy' in configuration_text,
          'docs/configuration.md must say host-only MCP is enforced by policy')
    check('trusted input' in configuration_text,
          'docs/configuration.md must say clone agent/skill definitions are trusted input')
    check('@brave/brave-search-mcp-server@2.1.5' in configuration_text,
          'docs/configuration.md must pin the Brave MCP package')
    check('a guardrail, not a sandbox' in readme_text,
          'README.md must say read-only is a guardrail, not a sandbox')
    check('new host search server' in configuration_text and
          'search-` prefix' in configuration_text,
          'docs/configuration.md must say every new host search server uses the search- prefix')
    check('non-search host MCP server' in configuration_text and
          'non-research agent' in configuration_text,
          'docs/configuration.md must say a non-search host MCP needs a deny in every non-research agent')
    check('Two read-only bind mounts' in readme_text,
          'README.md must say two read-only bind mounts remain after Brave removal')
    check('`/etc/opencode` to be mounted and read-only' in configuration_text,
          'docs/configuration.md smoke-real note must mention the /etc/opencode overlay')

    model_section = section_text(
        configuration_text, 'Change an agent model')
    check(model_section is not None,
          'docs/configuration.md missing the Change an agent model section')
    if model_section is not None:
        for marker in ('model:', 'test/devcontainer-smoke.sh', 'same change'):
            check(marker in model_section,
                  f'docs/configuration.md model section missing {marker!r}')

    tdd_section = section_text(
        readme_text, 'Test-driven development')
    check(tdd_section is not None,
          'README.md missing the Test-driven development section')
    if tdd_section is not None:
        for marker in ('red-green-refactor', 'explicit user approval'):
            check(marker in tdd_section,
                  f'README.md TDD section missing {marker!r}')

    check('scripts/update-writing-skills.sh --check' in readme_text,
          "README.md missing update command 'scripts/update-writing-skills.sh --check'")

    code_review_skill = repo / '.opencode' / 'skills' / 'code-review' / 'SKILL.md'
    check(code_review_skill.is_file(), 'code-review skill missing')
    if code_review_skill.is_file():
        banned = 'Ask the orchestrator for anything missing before you start.'
        check(banned not in code_review_skill.read_text(),
              'code-review skill must not tell reviewers to ask the orchestrator before starting')

    orchestration_skill = repo / '.opencode' / 'skills' / 'orchestration' / 'SKILL.md'
    check(orchestration_skill.is_file(), 'orchestration skill missing')
    if orchestration_skill.is_file():
        orchestration_text = orchestration_skill.read_text()
        check('readlink -f' in orchestration_text and 'symlink' in orchestration_text,
              'orchestration skill must resolve copy-writer paths and reject symlinks')

update_script = repo / 'scripts' / 'update-writing-skills.sh'
check(update_script.is_file(), 'writing skills update script missing')
if update_script.is_file():
    script_text = update_script.read_text()
    for pin in upstream_pins.values():
        check(pin in script_text, f'update script missing pinned commit {pin}')
    check('TW_EXCLUDE="diagramming-processes"' in script_text,
          'update script must exclude the local diagramming skill')
    check('--exclude "$TW_EXCLUDE"' in script_text,
          'update script --check must exclude the local diagramming skill')
    tw_rm_lines = [line.strip() for line in script_text.splitlines()
                   if 'rm -rf' in line and 'TW_DEST' in line]
    check(tw_rm_lines == ['rm -rf "$TW_DEST"/*/',
                          'rm -rf "$TW_DEST/$TW_EXCLUDE"'],
          f'update script must remove only vendored skill directories: {tw_rm_lines}')
    eos_rm_lines = [line.strip() for line in script_text.splitlines()
                    if 'rm -rf' in line and 'EOS_DEST' in line]
    check(not eos_rm_lines,
          f'update script must not remove the EOS tree: {eos_rm_lines}')
    check('cp "$tmp/elements-of-style/skills/writing-clearly-and-concisely/elements-of-style.md"' in script_text,
          'update script must copy only the EOS reference text')

renderer = repo / 'scripts' / 'render-excalidraw.sh'
check(renderer.is_file(), 'Excalidraw renderer missing')
if renderer.is_file():
    renderer_text = renderer.read_text()
    check('0.3.0' in renderer_text, 'Excalidraw renderer must pin 0.3.0')
    check('@excalidraw/cli' in renderer_text,
          'Excalidraw renderer must use the official CLI')
    check('--scale' in renderer_text, 'Excalidraw renderer must set a scale')
    check('--out' in renderer_text, 'Excalidraw renderer must set an output path')
    check('--browser-path' in renderer_text,
          'Excalidraw renderer must pass the browser path')

for mount in dc.get('mounts', []):
    m = dict(part.split('=', 1) for part in mount.split(',') if '=' in part)
    target = m.get('target') or m.get('dst') or ''
    check(target.startswith('/home/developer') or target == '/etc/opencode',
          f'mount target outside developer home: {target}')
    check('/home/vscode' not in target, f'vscode mount target: {target}')
check(any('source=kubeconfig' in mount and 'target=/home/developer/.kube' in mount
          for mount in dc.get('mounts', [])),
      'devcontainer.json must mount the kubeconfig volume at /home/developer/.kube')
check(any('source=opencode-config' in mount
          and 'target=/home/developer/.config/opencode' in mount
          for mount in dc.get('mounts', [])),
      'devcontainer.json must mount the opencode-config volume at /home/developer/.config/opencode')

# --- host MCP overlay ---
check(dc.get('initializeCommand') == 'bash .devcontainer/host-init.sh',
      'initializeCommand must run bash .devcontainer/host-init.sh')
check(dc.get('updateRemoteUserUID') is True,
      'updateRemoteUserUID must be true')
overlay_mounts = []
for mount in dc.get('mounts', []):
    parts = mount.split(',')
    m = dict(part.split('=', 1) for part in parts if '=' in part)
    target = m.get('target') or m.get('dst') or ''
    if target == '/etc/opencode':
        overlay_mounts.append((parts, m))
check(len(overlay_mounts) == 1,
      'devcontainer.json must mount the host overlay at /etc/opencode once')
if overlay_mounts:
    parts, m = overlay_mounts[0]
    check((m.get('src') or m.get('source')) == '${localEnv:HOME}/.devcontainer/opencode',
          'host overlay mount must use the host config directory')
    check(m.get('type') == 'bind', 'host overlay mount must be a bind mount')
    check('ro' in parts, 'host overlay mount must be read-only')
    check('bind-create-src' not in parts,
          'host overlay mount must not use bind-create-src')

host_init = repo / '.devcontainer' / 'host-init.sh'
check(host_init.is_file(), 'host-init.sh missing')
example_dir = repo / '.devcontainer' / 'examples' / 'opencode'
example_config = example_dir / 'opencode.json'
example_agent = example_dir / 'agents' / 'research.md'
check(example_config.is_file(), 'host overlay example opencode.json missing')
check(example_agent.is_file(), 'host overlay example research.md missing')
if example_config.is_file():
    example_text = example_config.read_text()
    for server in ('search-parallel', 'search-brave'):
        check(f'"{server}"' in example_text,
              f'host overlay example must define {server}')
    for server in ('parallel-search', 'brave-search-mcp-server'):
        check(f'"{server}"' not in example_text,
              f'host overlay example must not define the legacy {server} server name')
    example = json.loads(example_text)
    example_perms = example.get('permissions', [])
    example_policies = example.get('policies', [])
    mcp_use_grants = [rule for rule in example_policies
                      if rule.get('action') == 'mcp.use']
    check(len(mcp_use_grants) == 1
          and mcp_use_grants[0].get('resource') == 'search-*'
          and mcp_use_grants[0].get('effect') == 'allow',
          'host overlay example must allow mcp.use search-* in one policy')
    check(not any(rule.get('action') in ('mcp.use', 'plugin.use')
                  for rule in example_perms),
          'host overlay example must not put mcp.use/plugin.use under permissions')
    brave = example.get('mcp', {}).get('servers', {}).get('search-brave', {})
    check('@brave/brave-search-mcp-server@2.1.5' in brave.get('command', []),
          'host overlay example must pin @brave/brave-search-mcp-server@2.1.5')
    check(brave.get('environment', {}).get('BRAVE_API_KEY')
          == '{file:/etc/opencode/secrets/brave_api_key}',
          'host overlay example must read the Brave key from the overlay secret file')
if example_agent.is_file():
    check('description:' in example_agent.read_text(),
          'host overlay example research override must define a description')

smoke_text = (repo / 'test' / 'devcontainer-smoke.sh').read_text()
overlay_heredoc = re.search(
    r'cat >"\$COPY/host-opencode/opencode\.json" <<\'JSON\'\n(.*?)\nJSON',
    smoke_text, re.S)
check(overlay_heredoc is not None, 'hermetic host overlay heredoc missing')
if overlay_heredoc:
    heredoc = overlay_heredoc.group(1)
    check('"enabled": true' in heredoc,
          'hermetic host overlay probe must be enabled so it can be listed')
    overlay_json = json.loads(heredoc)
    overlay_perms = overlay_json.get('permissions', [])
    overlay_policies = overlay_json.get('policies', [])
    check(any(rule.get('action') == 'mcp.use'
              and rule.get('resource') == 'search-*'
              and rule.get('effect') == 'allow'
              for rule in overlay_policies),
          'hermetic host overlay must allow mcp.use search-* in policies')
    check(not any(rule.get('action') in ('mcp.use', 'plugin.use')
                  for rule in overlay_perms),
          'hermetic host overlay must not put mcp.use/plugin.use under permissions')
run_smoke_pos = smoke_text.find('\nrun_smoke() {')
run_smoke_end = smoke_text.find('\nrun_paste() {', run_smoke_pos)
smoke_body = (smoke_text[run_smoke_pos:run_smoke_end]
              if run_smoke_pos != -1 and run_smoke_end != -1 else '')
run_pre_pos = smoke_text.find('\nrun_pre_smoke() {')
run_pre_end = smoke_text.find('\nrun_smoke() {', run_pre_pos)
pre_body = (smoke_text[run_pre_pos:run_pre_end]
            if run_pre_pos != -1 and run_pre_end != -1 else '')
check(pre_body != '', 'run_pre_smoke function missing')
marker_pos = smoke_body.find('/workspace/.dc-smoke-prefix')
guard_pos = smoke_body.find('if [ "$hermetic" -eq 1 ]')
desc_pos = smoke_body.find('Host test research override')
probe_pos = smoke_body.find('check "host overlay: search-probe listed"')
gate_end_pos = smoke_body.find('check "host overlay: /etc/opencode read-only"')
repo_clone_pos = smoke_body.find('repo clone: local remote')
repo_worktree_pos = smoke_body.find('repo worktree: path exists')
check(marker_pos != -1, 'run_smoke must detect the disposable copy marker')
check(guard_pos != -1 and marker_pos < guard_pos,
      'run_smoke must gate hermetic checks on the disposable copy')
check(guard_pos != -1 and desc_pos > guard_pos,
      'research override assertion must be inside the hermetic gate')
for marker in ("research.get('system'", 'Host test research override body',
               'research/host/**', "research.get('model'"):
    check(marker in smoke_body,
          f'host override test must assert {marker!r}')
check(guard_pos != -1 and probe_pos > guard_pos,
      'search-probe assertion must be inside the hermetic gate')
for marker in ('project-probe', 'project-plugin-ran', 'project-plugin-loaded'):
    check(marker in smoke_body,
          f'run_smoke must assert the project probe deny {marker!r}')
for marker in ('invalid worktree name', 'invalid fork owner',
               'clone source must not contain', 'invalid pull request number'):
    check(marker in smoke_body,
          f'run_smoke must assert the C1 validation message {marker!r}')
check(re.search(r'\bdie\b', smoke_body) is None,
      'run_smoke must not call the host-only die helper inside the container')
check(guard_pos != -1 and gate_end_pos != -1 and guard_pos < repo_clone_pos < gate_end_pos,
      'repo clone test must be inside the disposable-copy gate')
check(guard_pos != -1 and gate_end_pos != -1 and guard_pos < repo_worktree_pos < gate_end_pos,
      'repo worktree test must be inside the disposable-copy gate')
check('hermetic repo remote missing' not in smoke_body,
      'repo test must skip, not fail, when the hermetic remote is absent')
check('cd "$clone_dir" && opencode --standalone debug agents' in smoke_body,
      'clone inheritance test must run OpenCode from the clone')
check('clone inheritance: global link' in smoke_body
      and '$HOME/.config/opencode/' in smoke_body,
      'clone inheritance test must assert the global agent symlink')
for link in ('agents/design-intelligent.md', 'agents/implementer-intelligent.md'):
    check(link in smoke_body,
          f'clone inheritance test must assert the global agent link {link}')
for marker in ("'design-intelligent'", "'implementer-intelligent'",
               "'kimi-k3.2-flash'",
               "assert resolved.get('variant') == 'max'",
               "assert model.get('variant') == 'max'"):
    check(marker in smoke_body,
          f'run_smoke must assert tier roster marker {marker!r}')

copy_start = smoke_text.find('prepare_copy() {')
copy_end = smoke_text.find('\n}\n\nlast_copy() {', copy_start)
copy_body = smoke_text[copy_start:copy_end] if copy_start != -1 and copy_end != -1 else ''
check(copy_body != '', 'prepare_copy function missing')
if copy_body:
    copy_lines = copy_body.splitlines()
    rsync_line = next((line for line in copy_lines if re.match(r'\s*rsync\b', line)), '')
    tar_line = next((line for line in copy_lines if re.search(r'\btar\b', line)
                     and '--exclude' in line), '')
    check('--exclude repos' in rsync_line,
          'prepare_copy rsync must exclude repos/')
    check('--exclude repos' in tar_line,
          'prepare_copy tar fallback must exclude repos/')
    for marker in ("parts.get('source')", "assert '${localEnv:HOME}' not in",
                   'source.startswith(copy'):
        check(marker in copy_body,
              f'prepare_copy must parse the rewritten devcontainer with {marker!r}')
    check('$COPY/host-github' in copy_body,
          'prepare_copy must create a disposable GitHub fixture')
    check('host-brave.env' not in copy_body and '.dc/brave' not in copy_body,
          'prepare_copy must not rewrite or create a legacy Brave .env fixture')

# The smoke copy must prefix EVERY declared type=volume source, so a new volume
# cannot leak test traffic into the user's real one. Run prepare_copy's own
# rewrite program over a throwaway devcontainer.json and compare.
def mount_fields(mount):
    return dict(part.split('=', 1) for part in mount.split(',') if '=' in part)

def volume_sources(mounts):
    sources = {}
    for mount in mounts:
        fields = mount_fields(mount)
        if fields.get('type') == 'volume':
            sources[fields.get('target') or fields.get('dst') or ''] = (
                fields.get('source') or fields.get('src') or '')
    return sources

declared_volumes = volume_sources(dc.get('mounts', []))
rewrite_probe = 'dcsmoke-probe-'
rewrite_match = re.search(
    r"python3 - \"\$COPY/\.devcontainer/devcontainer\.json\" \"\$PREFIX\" \"\$COPY\" <<'PY'\n(.*?)\nPY\n",
    copy_body, re.S)
rewritten_volumes = {}
if rewrite_match and declared_volumes:
    with tempfile.TemporaryDirectory() as probe_dir:
        probe_path = pathlib.Path(probe_dir) / 'devcontainer.json'
        probe_path.write_text(dc_path.read_text())
        probe = subprocess.run(
            [sys.executable, '-c', rewrite_match.group(1),
             str(probe_path), rewrite_probe, probe_dir],
            capture_output=True, text=True)
        if probe.returncode == 0:
            rewritten_volumes = volume_sources(json.loads(probe_path.read_text())['mounts'])
check(rewritten_volumes == {target: rewrite_probe + source
                            for target, source in declared_volumes.items()}
      and rewritten_volumes.get('/home/developer/.config/opencode')
      == rewrite_probe + 'opencode-config',
      'prepare_copy must rewrite every declared type=volume source')

# run_recreate must prove persistence across a real recreate: write a sentinel
# between two `devcontainer up` runs, then assert it and the control-plane links
# survived the second up.
recreate_start = smoke_text.find('\nrun_recreate() {')
recreate_end = smoke_text.find('\n}\n\nrun_fresh() {', recreate_start)
recreate_body = (smoke_text[recreate_start:recreate_end]
                 if recreate_start != -1 and recreate_end != -1 else '')
check(recreate_body != '', 'run_recreate function missing')
if recreate_body:
    first_up = recreate_body.find('run_up')
    sentinel_pos = recreate_body.find('smoke-sentinel')
    second_up = recreate_body.find('run_up', first_up + 1)
    check('$HOME/.config/opencode/cli.json' in recreate_body and sentinel_pos != -1,
          'run_recreate must write and reassert the cli.json sentinel')
    check('--container-id' in recreate_body,
          'run_recreate must exec in the container by id')
    check(first_up != -1 and sentinel_pos > first_up and second_up > sentinel_pos,
          'run_recreate must write the sentinel between two devcontainer up runs')
    check('agents/orchestrator.md' in recreate_body
          and 'agents/design-intelligent.md' in recreate_body
          and 'agents/implementer-intelligent.md' in recreate_body
          and 'skills/orchestration' in recreate_body
          and '/workspace/.opencode' in recreate_body,
          'run_recreate must re-check the control-plane symlinks after recreation')
    check('run_smoke' in recreate_body,
          'run_recreate must run the runtime smoke after the recreate')

# M1: a fresh settings volume starts empty and is owned by the runtime user, so
# a persisted config cannot mask a broken first create. Assert before run_smoke.
fresh_start = smoke_text.find('\nrun_fresh() {')
fresh_end = smoke_text.find('\n}\n\nrun_tz() {', fresh_start)
fresh_body = (smoke_text[fresh_start:fresh_end]
              if fresh_start != -1 and fresh_end != -1 else '')
check(fresh_body != '', 'run_fresh function missing')
if fresh_body:
    cli_assert = 'test ! -e "$HOME/.config/opencode/cli.json"'
    check(cli_assert in fresh_body,
          'run_fresh must assert a fresh settings volume starts empty')
    check("stat -c '%U'" in fresh_body and '= developer' in fresh_body,
          'run_fresh must assert the settings directory is owned by developer')
    check(fresh_body.find(cli_assert) < fresh_body.find('run_smoke'),
          'run_fresh must assert the fresh volume before run_smoke')

dockerfile = dockerfile_path.read_text()
check(re.search(r'useradd\b[^\n]*--shell\s+/bin/bash', dockerfile) is not None,
      'Dockerfile useradd must set --shell /bin/bash')
apt_block = re.search(r'(?ms)^RUN apt-get update.*?rm -rf /var/lib/apt/lists/\*', dockerfile)
check(apt_block is not None, 'Dockerfile apt package block not found')
if apt_block:
    for pkg in ('libatomic1', 'openssh-client', 'openssl', 'firefox-esr', 'ripgrep', 'less',
                'locales', 'unzip', 'zip', 'bash-completion', 'python3', 'python3-venv', 'pipx',
                'make', 'gcc', 'g++', 'libc6-dev'):
        check(re.search(rf'(?m)^\s*{re.escape(pkg)}\s*(?:\\\s*)?$', apt_block.group(0)) is not None,
              f'Dockerfile apt package block must install {pkg}')

# The image trusts the fixed workspace path in /etc/gitconfig so root, cron, and
# clean-environment shells work without the post-create fallback. The fixed path
# only: a wildcard would be a broad privilege grant.
system_safe_run = ('RUN git config --system --add safe.directory /workspace '
                   '&& git config --system --get-all safe.directory | grep -qxF /workspace')
check(system_safe_run in dockerfile,
      'Dockerfile must add /workspace to the system safe.directory')
system_safe_pos = dockerfile.find(system_safe_run)
first_user_switch = re.search(r'(?m)^USER \$USERNAME\s*$', dockerfile)
check(system_safe_pos != -1 and apt_block is not None
      and system_safe_pos > apt_block.end(),
      'Dockerfile must add the system safe.directory after the apt package block')
check(system_safe_pos != -1 and first_user_switch is not None
      and system_safe_pos < first_user_switch.start(),
      'Dockerfile must add the system safe.directory as root')
check("safe.directory '*'" not in dockerfile
      and re.search(r'--add\s+safe\.directory\s+\*', dockerfile) is None
      and re.search(r'--add\s+safe\.directory\s+"?\*"?', dockerfile) is None
      and re.search(r'safe\.directory\s+"?\*"', dockerfile) is None,
      'Dockerfile must not wildcard the system safe.directory')
check(re.search(r'safe\.directory\s+"?\$\(', dockerfile) is None,
      'Dockerfile must not shell-expand the system safe.directory')
check(re.search(r'^ENV LANG=en_US\.UTF-8', dockerfile, re.M) is not None,
      'Dockerfile must set ENV LANG=en_US.UTF-8')
check('chown -R $USERNAME:$USERNAME' in dockerfile,
      'Dockerfile must chown pre-created volume mount targets')
check('/home/$USERNAME/.local' in dockerfile and '/home/$USERNAME/.config' in dockerfile,
      'Dockerfile must chown the .local and .config parents')
chown_block = re.search(r'chown -R \$USERNAME:\$USERNAME(.*?)(?:\n\s*&&|\n\n)', dockerfile, re.S)
check(chown_block is None or '/worktrees' not in chown_block.group(0),
      'Dockerfile must not chown /worktrees')
check('ln -s /workspace/repos /worktrees' in dockerfile,
      'Dockerfile must link /worktrees to /workspace/repos')
check(not re.search(r'(?m)^\s*/worktrees\s*\\?\s*$', dockerfile),
      'Dockerfile must not pre-create /worktrees as a directory')
for arg in ('NVIM_VERSION', 'STARSHIP_VERSION', 'GLOW_VERSION',
            'KUBECTL_VERSION', 'HELM_VERSION',
            'GLOW_SHA256_AMD64', 'GLOW_SHA256_ARM64',
            'KUBECTL_SHA256_AMD64', 'KUBECTL_SHA256_ARM64',
            'HELM_SHA256_AMD64', 'HELM_SHA256_ARM64'):
    check(re.search(rf'^ARG {re.escape(arg)}=\S+', dockerfile, re.M) is not None,
          f'Dockerfile must pin {arg}')
for arg in ('GLOW_SHA256_AMD64', 'GLOW_SHA256_ARM64',
            'KUBECTL_SHA256_AMD64', 'KUBECTL_SHA256_ARM64',
            'HELM_SHA256_AMD64', 'HELM_SHA256_ARM64'):
    digest = re.search(rf'^ARG {re.escape(arg)}=(\S+)\s*$', dockerfile, re.M)
    check(digest is not None and re.fullmatch(r'[0-9a-f]{64}', digest.group(1)) is not None,
          f'Dockerfile {arg} must be 64-character lowercase hex')
check(re.search(r'dl\.k8s\.io/release/\$\{KUBECTL_VERSION\}/bin/linux/\$\{arch\}/kubectl', dockerfile) is not None,
      'Dockerfile must download kubectl from dl.k8s.io with ${KUBECTL_VERSION} and ${arch}')
helm_url = re.search(
    r'https://get\.helm\.sh/(?:\$helm_asset|helm-\$\{HELM_VERSION\}-linux-\$\{arch\}\.tar\.gz)',
    dockerfile)
check(helm_url is not None
      and re.search(r'helm-\$\{HELM_VERSION\}-linux-\$\{arch\}\.tar\.gz', dockerfile) is not None,
      'Dockerfile must download the canonical Helm tarball from get.helm.sh with ${HELM_VERSION} and ${arch}')
check(dockerfile.count('sha256sum --strict -c -') >= 3,
      'Dockerfile must verify kubectl, Helm, and Glow downloads with sha256sum --strict -c -')
check("printf '%s  kubectl\\n'" in dockerfile,
      'Dockerfile must synthesize the kubectl checksum line')
check("printf '%s  %s\\n'" in dockerfile,
      'Dockerfile must synthesize the Helm checksum line')
check('nvim-linux-${nvim_arch}.tar.gz' in dockerfile, 'Dockerfile must install Neovim')
check('starship.rs/install.sh' in dockerfile, 'Dockerfile must install Starship')
check(re.search(r'https://github\.com/charmbracelet/glow/releases/download/\$\{GLOW_VERSION\}/\$glow_asset', dockerfile) is not None,
      'Dockerfile must download the Glow release tarball with ${GLOW_VERSION}')
check('glow_${glow_version}_Linux_${glow_arch}.tar.gz' in dockerfile,
      'Dockerfile must use the canonical Glow asset name')
check('amd64) glow_arch=x86_64' in dockerfile and 'arm64) glow_arch=arm64' in dockerfile,
      'Dockerfile must map amd64/arm64 to the Glow release architectures')
check('Unsupported architecture for Glow' in dockerfile,
      'Dockerfile must reject unsupported architectures for Glow')
check('glow --version' in dockerfile, 'Dockerfile must print the Glow version')
check('SPECIFY_VERSION' not in dockerfile, 'Dockerfile must not pin SPECIFY_VERSION')
check('specify' not in dockerfile.lower(), 'Dockerfile must not install Spec Kit')
check('spec-kit' not in dockerfile.lower(), 'Dockerfile must not mention Spec Kit')

# --- pinned nvm and Node.js toolchain ---
nvm_version = re.search(r'^ARG NVM_VERSION=(\S+)\s*$', dockerfile, re.M)
check(nvm_version is not None and nvm_version.group(1) == 'v0.41.0',
      'Dockerfile must pin ARG NVM_VERSION=v0.41.0')
node_version = re.search(r'^ARG NODE_VERSION=(\S+)\s*$', dockerfile, re.M)
check(node_version is not None and node_version.group(1) == '26.13.1',
      'Dockerfile must pin ARG NODE_VERSION=26.13.1')
nvm_sha = re.search(r'^ARG NVM_INSTALL_SHA256=(\S+)\s*$', dockerfile, re.M)
check(nvm_sha is not None
      and nvm_sha.group(1) == '045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b',
      'Dockerfile must pin the approved ARG NVM_INSTALL_SHA256 digest')
check(nvm_sha is not None and re.fullmatch(r'[0-9a-f]{64}', nvm_sha.group(1)) is not None,
      'Dockerfile NVM_INSTALL_SHA256 must be 64-character lowercase hex')
check(re.search(r'https://raw\.githubusercontent\.com/nvm-sh/nvm/\$\{NVM_VERSION\}/install\.sh', dockerfile) is not None,
      'Dockerfile must download the versioned nvm install.sh with ${NVM_VERSION}')
nvm_checksum = re.search(
    r"printf '%s  %s\\n' \"\$NVM_INSTALL_SHA256\"\s+/tmp/nvm-install\.sh\s*\|\s*sha256sum --strict -c -",
    dockerfile)
check(nvm_checksum is not None,
      'Dockerfile must verify the nvm installer with '
      'printf ... "$NVM_INSTALL_SHA256" /tmp/nvm-install.sh | sha256sum --strict -c -')
check('PROFILE=/dev/null' in dockerfile,
      'Dockerfile must run the nvm installer with PROFILE=/dev/null')
check('NVM_NO_SOURCE_FALLBACK=1' in dockerfile,
      'Dockerfile must set NVM_NO_SOURCE_FALLBACK=1')
check(re.search(r'NVM_NO_SOURCE_FALLBACK=1\s+nvm\s+install\s+"\$NODE_VERSION"', dockerfile) is not None,
      'Dockerfile must run NVM_NO_SOURCE_FALLBACK=1 nvm install "$NODE_VERSION"')
nvm_install_source = re.search(
    r'(?m)^\s*\.\s+"\$NVM_DIR/nvm\.sh"\s+--no-use[^\n]*\n'
    r'\s*NVM_NO_SOURCE_FALLBACK=1\s+nvm\s+install',
    dockerfile)
check(nvm_install_source is not None,
      'Dockerfile must source nvm.sh --no-use on the line before '
      'NVM_NO_SOURCE_FALLBACK=1 nvm install')
check(re.search(r'\.\s+"\$NVM_DIR/nvm\.sh"\s+--no-use', dockerfile) is not None,
      'Dockerfile must source nvm.sh --no-use')
check(re.search(r'nvm\s+alias\s+default\s+"\$NODE_VERSION"', dockerfile) is not None,
      'Dockerfile must run nvm alias default "$NODE_VERSION"')
check(re.search(r'nvm\s+use\s+default\b', dockerfile) is not None,
      'Dockerfile must run nvm use default')
check(re.search(r'test\s+-L\s+"\$NVM_DIR/current"', dockerfile) is not None,
      'Dockerfile must assert $NVM_DIR/current is a symlink')
check('SHELL ["/bin/bash", "-c"]' in dockerfile,
      'Dockerfile must switch SHELL to ["/bin/bash", "-c"] for nvm')
check(re.search(r'^ENV HOME=/home/\$\{USERNAME\}\s*$', dockerfile, re.M) is not None,
      'Dockerfile must declare ENV HOME=/home/${USERNAME}')
check(re.search(r'^ENV NVM_DIR=/home/\$\{USERNAME\}/\.nvm\s*$', dockerfile, re.M) is not None,
      'Dockerfile must declare ENV NVM_DIR=/home/${USERNAME}/.nvm')
check(re.search(r'^ENV NVM_SYMLINK_CURRENT=true\s*$', dockerfile, re.M) is not None,
      'Dockerfile must declare ENV NVM_SYMLINK_CURRENT=true')
check('ENV PATH="$NVM_DIR/current/bin:$PATH"' in dockerfile,
      'Dockerfile must put $NVM_DIR/current/bin on PATH')
for cmd in ('node --version', 'npm --version', 'npx --version'):
    check(cmd in dockerfile, f'Dockerfile must print {cmd} after the nvm install')
check(re.search(r'\bnpm\s+install\b', dockerfile) is None,
      'Dockerfile must not npm install packages into the image')
check(re.search(r'\bpnpm\s+install\b', dockerfile) is None,
      'Dockerfile must not pnpm install packages into the image')

shell_pos = dockerfile.find('SHELL ["/bin/bash", "-c"]')
home_pos = dockerfile.find('ENV HOME=')
nvm_dir_pos = dockerfile.find('ENV NVM_DIR=')
symlink_env_pos = dockerfile.find('ENV NVM_SYMLINK_CURRENT=')
nvm_install_pos = dockerfile.find('NVM_NO_SOURCE_FALLBACK=1 nvm install')
path_pos = dockerfile.find('ENV PATH="$NVM_DIR/current/bin:$PATH"')
nvm_checksum_pos = nvm_checksum.start() if nvm_checksum else -1
nvm_exec_pos = dockerfile.find('PROFILE=/dev/null bash')
check(shell_pos != -1 and nvm_install_pos != -1 and shell_pos < nvm_install_pos,
      'Dockerfile SHELL must precede the nvm install')
check(home_pos != -1 and nvm_install_pos != -1 and home_pos < nvm_install_pos,
      'Dockerfile ENV HOME must precede the nvm install')
check(nvm_dir_pos != -1 and nvm_install_pos != -1 and nvm_dir_pos < nvm_install_pos,
      'Dockerfile ENV NVM_DIR must precede the nvm install')
check(symlink_env_pos != -1 and nvm_install_pos != -1 and symlink_env_pos < nvm_install_pos,
      'Dockerfile ENV NVM_SYMLINK_CURRENT must precede the nvm install')
check(path_pos != -1 and nvm_install_pos != -1 and path_pos > nvm_install_pos,
      'Dockerfile ENV PATH must follow the nvm install')
check(path_pos != -1 and nvm_dir_pos != -1 and path_pos > nvm_dir_pos,
      'Dockerfile ENV PATH must follow ENV NVM_DIR')
check(nvm_checksum_pos != -1 and nvm_exec_pos != -1 and nvm_checksum_pos < nvm_exec_pos,
      'Dockerfile must verify the nvm installer before executing it')
if apt_block:
    for debian_pkg in ('nodejs', 'npm'):
        check(re.search(
            rf'(?m)^\s*{debian_pkg}(?:[:=][^\s#\\]+)?\s*(?:#.*)?\\?\s*$',
            apt_block.group(0)) is None,
              f'Dockerfile apt block must not install Debian {debian_pkg}')

# --- pinned OpenCode CLI ---
opencode_version_arg = re.search(r'^ARG OPENCODE_VERSION=2\.6\.7\s*$', dockerfile, re.M)
check(opencode_version_arg is not None,
      'Dockerfile must pin ARG OPENCODE_VERSION=2.6.7')

# --- pinned OpenSpec standalone CLI ---
openspec_version = re.search(r'^ARG OPENSPEC_VERSION=(\S+)\s*$', dockerfile, re.M)
check(openspec_version is not None and openspec_version.group(1) == 'v2.1.1',
      'Dockerfile must pin ARG OPENSPEC_VERSION=v2.1.1')
openspec_digests = {
    'OPENSPEC_SHA256_AMD64':
        '22f0c7c96cc14138becb42aa98e589050c94cda793cbefd7e7ac2d7dee78b6d5',
    'OPENSPEC_SHA256_ARM64':
        'b7ab16e4138e88df2d2ddc13e687bf20f6fe22751db68492d48e00d77b0183da',
}
for arg, approved in openspec_digests.items():
    digest = re.search(rf'^ARG {re.escape(arg)}=(\S+)\s*$', dockerfile, re.M)
    check(digest is not None and digest.group(1) == approved,
          f'Dockerfile must pin the approved ARG {arg} digest')
    check(digest is not None and re.fullmatch(r'[0-9a-f]{64}', digest.group(1)) is not None,
          f'Dockerfile {arg} must be 64-character lowercase hex')
check('amd64) openspec_arch=x64' in dockerfile
      and 'arm64) openspec_arch=arm64' in dockerfile,
      'Dockerfile must map amd64/arm64 to the OpenSpec release architectures')
check('Unsupported architecture for OpenSpec' in dockerfile,
      'Dockerfile must reject unsupported architectures for OpenSpec')
check('openspec-linux-${openspec_arch}.tar.gz' in dockerfile,
      'Dockerfile must use the canonical OpenSpec asset name')
check(re.search(
    r'https://github\.com/Fission-AI/OpenSpec/releases/download/'
    r'\$\{OPENSPEC_VERSION\}/\$openspec_asset', dockerfile) is not None,
      'Dockerfile must download the OpenSpec tarball from the official '
      'release URL with ${OPENSPEC_VERSION}')
openspec_checksum = re.search(
    r"printf '%s  %s\\n' \"\$openspec_sha256\" \"\$openspec_asset\""
    r"\s*\|\s*\(cd \"\$tmp\" && sha256sum --strict -c -\)",
    dockerfile)
check(openspec_checksum is not None,
      'Dockerfile must verify the OpenSpec tarball with '
      'printf ... | sha256sum --strict -c -')
check(re.search(
    r'tar\s+-xzf\s+"\$tmp/\$openspec_asset"\s+-C\s+"\$tmp"\s+openspec\b',
    dockerfile) is not None,
      'Dockerfile must extract only openspec from the OpenSpec tarball')
check(re.search(
    r'install\s+-m\s+0755\s+"\$tmp/openspec"\s+/usr/local/bin/openspec',
    dockerfile) is not None,
      'Dockerfile must install openspec at mode 0755 to /usr/local/bin/openspec')
check('env OPENSPEC_TELEMETRY=0 DO_NOT_TRACK=1 openspec --version' in dockerfile,
      'Dockerfile must run the telemetry-suppressed openspec --version check')
check('@fission-ai/openspec' not in dockerfile.lower(),
      'Dockerfile must not install OpenSpec from npm')
check(re.search(r'npm\s+install\s+(?:-g|--global)\b[^\n]*openspec', dockerfile,
                re.I) is None,
      'Dockerfile must not npm install OpenSpec')
openspec_check_pos = dockerfile.find(
    'env OPENSPEC_TELEMETRY=0 DO_NOT_TRACK=1 openspec --version')
first_user_line = re.search(r'(?m)^USER \$USERNAME\s*$', dockerfile)
check(openspec_check_pos != -1 and first_user_line is not None
      and openspec_check_pos < first_user_line.start(),
      'Dockerfile must install OpenSpec as root before USER $USERNAME')

# --- pinned bd (Beads) CLI ---
bd_version = re.search(r'^ARG BD_VERSION=(\S+)\s*$', dockerfile, re.M)
check(bd_version is not None and bd_version.group(1) == 'v1.3.4',
      'Dockerfile must pin BD_VERSION=v1.3.4')
bd_digests = {
    'BD_SHA256_AMD64':
        '175c26904bde3ff9168d2282ff6b56f17b17f60c22fa5acb3dacc9fb3465303a',
    'BD_SHA256_ARM64':
        'f4ee6eb3ec79bb2d7eb9d717c73efbcb6fa763cc70f726b4d055b72afdd68ad5',
}
for arg, approved in bd_digests.items():
    digest = re.search(rf'^ARG {re.escape(arg)}=(\S+)\s*$', dockerfile, re.M)
    check(digest is not None and digest.group(1) == approved,
          f'Dockerfile must pin the approved ARG {arg} digest')
    check(digest is not None and re.fullmatch(r'[0-9a-f]{64}', digest.group(1)) is not None,
          f'Dockerfile {arg} must be 64-character lowercase hex')
check('amd64) bd_sha256="${BD_SHA256_AMD64}"' in dockerfile
      and 'arm64) bd_sha256="${BD_SHA256_ARM64}"' in dockerfile,
      'Dockerfile must map amd64/arm64 to the pinned bd digests')
check('Unsupported architecture for bd' in dockerfile,
      'Dockerfile must reject unsupported architectures for bd')
check(re.search(
    r'https://github\.com/gastownhall/beads/releases/download/\$\{BD_VERSION\}/'
    r'beads_\$\{bd_version\}_linux_\$\{arch\}\.tar\.gz', dockerfile) is not None,
      'Dockerfile must download bd from the official release URL with ${BD_VERSION}')
bd_checksum = re.search(
    r"printf '%s  %s\\n' \"\$bd_sha256\" \"\$bd_asset\""
    r"\s*\|\s*\(cd \"\$tmp\" && sha256sum --strict -c -\)",
    dockerfile)
check(bd_checksum is not None,
      'Dockerfile must verify the bd tarball with '
      'printf ... | sha256sum --strict -c -')
check(re.search(
    r'tar\s+-xzf\s+"\$tmp/\$bd_asset"\s+-C\s+"\$tmp"\s+bd\b',
    dockerfile) is not None,
      'Dockerfile must extract only bd from the Beads tarball')
check(re.search(
    r'install\s+-m\s+0755\s+"\$tmp/bd"\s+/usr/local/bin/bd',
    dockerfile) is not None,
      'Dockerfile must install bd at mode 0755 to /usr/local/bin/bd')
check('BD_DISABLE_METRICS=1 DO_NOT_TRACK=1 bd version | '
      'grep -q "bd version ${bd_version}"' in dockerfile,
      'Dockerfile must gate the build on the pinned bd version with metrics disabled')
check(re.search(r'^ENV BD_DISABLE_METRICS=1\s*$', dockerfile, re.M) is not None,
      'Dockerfile must declare ENV BD_DISABLE_METRICS=1')
check('libzstd1' not in dockerfile,
      'Dockerfile must not install libzstd1 pre-emptively')
check(re.search(r'\bdolt\b', dockerfile, re.I) is None,
      'Dockerfile must not install dolt')
bd_check_pos = dockerfile.find(
    'BD_DISABLE_METRICS=1 DO_NOT_TRACK=1 bd version')
check(bd_check_pos != -1 and first_user_line is not None
      and bd_check_pos < first_user_line.start(),
      'Dockerfile must install bd as root before USER $USERNAME')

# --- nvm login and interactive shells ---
startup_targets = {
    '/etc/profile.d/00-nvm.sh': r' > /etc/profile\.d/00-nvm\.sh;',
    '/etc/bash.bashrc': r' >> /etc/bash\.bashrc;',
    '/home/developer/.bashrc': r' >> /home/developer/\.bashrc\b',
}


def startup_block(target):
    match = re.search(
        r"printf '%s\\n' ((?:(?!printf '%s\\n').)*?)" + target,
        dockerfile, re.S)
    if match is None:
        return None
    return '\n'.join(re.findall(r"'([^']*)'", match.group(1)))


startup_blocks = {}
for startup_path, target in startup_targets.items():
    check(startup_path in dockerfile,
          f'Dockerfile must write the nvm startup file {startup_path}')
    block = startup_block(target)
    check(block is not None,
          f'Dockerfile must write the {startup_path} block with printf')
    if block is None:
        continue
    startup_blocks[startup_path] = block
    check(block.count('# --- nvm ---') == 1,
          f'{startup_path} must contain exactly one # --- nvm --- marker')
    check(block.count('command -v nvm >/dev/null 2>&1') == 1,
          f'{startup_path} must contain exactly one command -v nvm guard')
    check(len(re.findall(r'\.\s+"\$NVM_DIR/nvm\.sh"\s+--no-use', block)) == 1,
          f'{startup_path} must source nvm.sh --no-use exactly once')
    check(len(re.findall(r'\.\s+"\$NVM_DIR/nvm\.sh"', block)) == 1,
          f'{startup_path} must contain exactly one nvm.sh source line, '
          f'always with --no-use')
    guard_pos = block.find('command -v nvm >/dev/null 2>&1')
    source_pos = block.find('. "$NVM_DIR/nvm.sh" --no-use')
    check(guard_pos != -1 and source_pos != -1 and guard_pos < source_pos,
          f'{startup_path} must guard the nvm.sh source before sourcing it')
    check('export NVM_DIR="/home/developer/.nvm"' in block,
          f'{startup_path} must export the developer NVM_DIR')

profile_block = startup_blocks.get('/etc/profile.d/00-nvm.sh', '')
check('export PATH="$NVM_DIR/current/bin:$PATH"' in profile_block,
      'profile.d block must add $NVM_DIR/current/bin to PATH')
profile_bash = profile_block.find('BASH_VERSION')
profile_source = profile_block.find('. "$NVM_DIR/nvm.sh" --no-use')
check(profile_bash != -1 and profile_source != -1 and profile_bash < profile_source,
      'profile.d block must guard the nvm.sh source with BASH_VERSION before sourcing')
check(remote_path == '${containerEnv:PATH}:/home/developer/.opencode/bin:/home/developer/.local/bin',
      'remoteEnv.PATH must stay exactly '
      '${containerEnv:PATH}:/home/developer/.opencode/bin:/home/developer/.local/bin')
check('nvm' not in remote_path.lower(),
      'remoteEnv.PATH must not add an nvm entry')

post = post_path.read_text()
check('# --- opencode host secrets ---' in post,
      'post-create.sh missing opencode host secrets marker')
check('{file:' in post, 'post-create.sh must validate {file:...} host secrets')
check('done < <(' in post,
      'post-create.sh secret validation must use process substitution')
check('vscode' not in post.lower(), 'post-create.sh still references vscode')
check('YQ_VERSION' not in post, 'post-create.sh should not reinstall yq')
check('export $(' not in post, 'post-create.sh uses unsafe export $(...)')
check('[ -f "$GITHUB_ENV_FILE" ]' in post, 'post-create.sh must use -f for env files')
check('# --- github env ---' in post, 'post-create.sh missing github env marker')
check('# --- brave env ---' not in post,
      'post-create.sh must not install the legacy Brave env loader')
check('BRAVE_ENV_FILE' not in post,
      'post-create.sh must not reference BRAVE_ENV_FILE')
check('chown -R --no-dereference "$DEV_USER:$DEV_USER" "$HOME/.nvm" "$HOME/.local" "$HOME/.config" "$HOME/.kube"' in post,
      'post-create.sh must chown .nvm, .local, .config, and .kube to the runtime user')
chown_line = re.search(r'chown -R --no-dereference.*', post)
check(chown_line is not None and '/worktrees' not in chown_line.group(0),
      'post-create.sh must not chown /worktrees')
check('specify' not in post.lower(), 'post-create.sh must not verify Spec Kit')
check('glow --version' in post, 'post-create.sh must verify Glow')
check('yq --version' in post, 'post-create.sh must verify yq')
check('# --- helm completion ---' in post, 'post-create.sh missing helm completion marker')
check('helm completion bash' in post, 'post-create.sh must set up helm completion')
check('kubectl version --client' in post, 'post-create.sh must verify kubectl')
check("helm version --template '{{.Version}}'" in post,
      'post-create.sh must verify the exact Helm version')
check(post.find('# --- helm completion ---') > post.find('# --- kubectl aliases ---'),
      'helm completion must be a separate block after the kubectl block')
check('touch "$HOME/.kube/config"' in post,
      'post-create.sh must create the container-local kubeconfig')
check('chmod 600 "$HOME/.kube/config"' in post,
      'post-create.sh must secure the container-local kubeconfig')
check('rm -f "$HOME/.kube/config.lock"' in post,
      'post-create.sh must remove stale kubeconfig lock files')
check('# --- devcontainer aliases ---' in post, 'post-create.sh must load the aliases config')
check('# --- terminal paste ---' in post, 'post-create.sh must harden terminal paste handling')
check('# --- starship prompt ---' in post, 'post-create.sh must load the Starship prompt')
check((repo / '.devcontainer' / 'aliases.sh').is_file(), 'aliases.sh missing')
check((repo / '.devcontainer' / 'starship.toml').is_file(), 'starship.toml missing')

github_mounts = []
for mount in dc.get('mounts', []):
    parts = mount.split(',')
    m = dict(part.split('=', 1) for part in parts if '=' in part)
    target = m.get('target') or m.get('dst') or ''
    if target == '/home/developer/.dc/github':
        github_mounts.append((parts, m))
check(len(github_mounts) == 1, 'devcontainer.json must mount the GitHub credential directory once')
if github_mounts:
    parts, m = github_mounts[0]
    check((m.get('src') or m.get('source')) == '${localEnv:HOME}/.devcontainer/github',
          'GitHub credential mount must use the host directory')
    check(m.get('type') == 'bind', 'GitHub credential mount must be a bind mount')
    check('ro' in parts, 'GitHub credential mount must be read-only')
    check('bind-create-src' in parts, 'GitHub credential mount must use bind-create-src')
check(not any('/.dc/github/.env' in mount for mount in dc.get('mounts', [])),
      'GitHub mount must be the directory, not the single .env file')
check(not any('/.dc/brave' in mount or '.devcontainer/brave' in mount
              for mount in dc.get('mounts', [])),
      'devcontainer.json must not mount the legacy Brave .env file')

for name in ('gh-app-token', 'gh-app'):
    helper = repo / '.devcontainer' / 'bin' / name
    check(helper.is_file(), f'{name} missing')
    check(os.access(helper, os.X_OK), f'{name} must be executable')

if apt_block:
    check(re.search(r'(?m)^\s*openssl\s*(?:\\\s*)?$', apt_block.group(0)) is not None,
          'Dockerfile apt package block must install openssl')
check('for helper in gh-app-token gh-app' in post,
      'post-create.sh must install both GitHub App helpers')
check('ln -sfn "$src" "$HOME/.local/bin/$helper"' in post,
      'post-create.sh must symlink the helpers into ~/.local/bin')

# --- multi-repo workspace ---
gitignore_path = repo / '.gitignore'
check(gitignore_path.is_file(), '.gitignore missing')
if gitignore_path.is_file():
    ignore_lines = set(gitignore_path.read_text().splitlines())
    check('/repos/' in ignore_lines, '.gitignore must contain /repos/')
    check('/.drafting/' in ignore_lines, '.gitignore must contain /.drafting/')
    check('/.devcontainer/drafting.json' in ignore_lines,
          '.gitignore must keep the drafting config lines')
    check('/.superpowers/' not in ignore_lines,
          '.gitignore must not contain /.superpowers/')
    check('docs/superpowers/' not in ignore_lines,
          '.gitignore must not contain docs/superpowers/')

check(not any('source=worktrees' in mount for mount in dc.get('mounts', [])),
      'devcontainer.json must not mount the worktrees volume')
check(not any((dict(part.split('=', 1) for part in mount.split(',') if '=' in part).get('target')
               or dict(part.split('=', 1) for part in mount.split(',') if '=' in part).get('dst'))
              == '/worktrees' for mount in dc.get('mounts', [])),
      'devcontainer.json must not mount anything at /worktrees')

check('mkdir -p /workspace/repos' in post,
      'post-create.sh must create /workspace/repos')
check('mountpoint -q /worktrees' in post,
      'post-create.sh must guard an old /worktrees mountpoint')
check(re.search(r'ln\s+-s(?:f)?n?\s+/workspace/repos\s+/worktrees', post) is not None,
      'post-create.sh must link /worktrees to /workspace/repos')
check('ln -sfn "$src" "$HOME/.local/bin/repo"' in post,
      'post-create.sh must symlink the repo helper into ~/.local/bin')

# --- drafting helper install and local fallback repair ---
drafting_helper = repo / '.devcontainer' / 'bin' / 'drafting'
check(drafting_helper.is_file(), '.devcontainer/bin/drafting missing')
check(os.access(drafting_helper, os.X_OK), '.devcontainer/bin/drafting must be executable')
check('src="/workspace/.devcontainer/bin/drafting"' in post,
      'post-create.sh must install the drafting helper from the repo bin')
check(re.search(
    r'if \[ -x "\$src" \]; then\n'
    r'\s*ln -sfn "\$src" "\$HOME/\.local/bin/drafting"\n'
    r'fi', post) is not None,
      'post-create.sh must symlink the drafting helper only when executable')
check('registry.yaml' not in post and 'openspec/stores' not in post,
      'post-create.sh must not create or copy the machine store registry')
check(re.search(r'(?m)^\s*mkdir[^\n]*/workspace/\.drafting\b', post) is None,
      'post-create.sh must not create /workspace/.drafting')
# The symlink and non-directory guards run before the store-backed skip and the
# directory repair, so a store-backed checkout with such an entry gets both the
# guard warning and the skip. This mirrors host-init.sh.
guard_order = [
    'if [ -L /workspace/.drafting ]; then',
    'elif [ -e /workspace/.drafting ] && [ ! -d /workspace/.drafting ]; then',
    'elif [ -f /workspace/.devcontainer/drafting.json ]; then',
    'elif [ -d /workspace/.drafting ]; then',
]
guard_positions = [post.find(marker) for marker in guard_order]
check(-1 not in guard_positions and guard_positions == sorted(guard_positions),
      'post-create.sh must order the .drafting guards: symlink, non-directory, '
      'store-backed skip, directory repair')
check(guard_positions[0] != -1 and guard_positions[2] != -1
      and guard_positions[0] < guard_positions[2],
      'post-create.sh must place the symlink guard before the store-backed skip')

drafting_if = 'if [ -L /workspace/.drafting ]; then'
drafting_fi = '\nfi\n'
drafting_start = post.find(drafting_if)
drafting_end = post.find(drafting_fi, drafting_start)
check(drafting_start != -1 and drafting_end != -1,
      'post-create.sh must guard a symlinked /workspace/.drafting before chmod')


def drafting_branch(marker):
    start = post.find(marker)
    if start == -1:
        return ''
    end = post.find('\nelif ', start + len(marker))
    block_end = post.find('\nfi\n', start + len(marker))
    if end == -1 or (block_end != -1 and block_end < end):
        end = block_end
    return post[start:end] if end != -1 else ''


symlink_branch = drafting_branch('if [ -L /workspace/.drafting ]; then')
nondir_branch = drafting_branch(
    'elif [ -e /workspace/.drafting ] && [ ! -d /workspace/.drafting ]; then')
store_block = drafting_branch(
    'elif [ -f /workspace/.devcontainer/drafting.json ]; then')
real_dir_branch = drafting_branch('elif [ -d /workspace/.drafting ]; then')
check('>&2' in symlink_branch,
      'post-create.sh must warn on stderr about a symlinked /workspace/.drafting')
check('chmod' not in symlink_branch,
      'post-create.sh must not chmod a symlinked /workspace/.drafting')
check('>&2' in nondir_branch and 'chmod' not in nondir_branch,
      'post-create.sh must warn about and not chmod a non-directory /workspace/.drafting')
check(store_block != '' and
      'chmod' not in store_block and
      'mkdir' not in store_block and
      '>&2' not in store_block,
      'post-create.sh must skip the .drafting repair when a store-backed drafting config exists')
check("stat -c '%a'" in real_dir_branch,
      'post-create.sh must read the fallback mode before chmod')
check('if ! chmod 700 -- /workspace/.drafting 2>/dev/null; then' in real_dir_branch,
      'post-create.sh must treat the fallback chmod as best-effort')
check('!= "700"' in real_dir_branch,
      'post-create.sh must skip the fallback chmod when the mode is already 700')
check('sudo chown -R' in real_dir_branch,
      'post-create.sh must name the actionable chown fix when the fallback chmod fails')
check('${fallback_mode:-unknown}' in real_dir_branch and
      '${fallback_owner:-unknown}' in real_dir_branch,
      'post-create.sh must report the observed mode and owner when the fallback chmod fails')
check('>&2' in real_dir_branch,
      'post-create.sh must warn on stderr when the fallback chmod fails')

host_init_case = 'T1j ' + 'host-init'
host_init_suite = 'host-init' + '-test.sh'
check(host_init_case in smoke_text and
      'bash -n "$SCRIPT_DIR/' + host_init_suite + '"' in smoke_text and
      'bash "$SCRIPT_DIR/' + host_init_suite + '"' in smoke_text,
      'test/host-init-test.sh missing from run_static')

# --- beads helper file, mode, and install ---
beads_helper = repo / '.devcontainer' / 'bin' / 'beads'
check(beads_helper.is_file(), '.devcontainer/bin/beads missing')
check(os.access(beads_helper, os.X_OK), '.devcontainer/bin/beads must be executable')
check(re.search(
    r'if \[ -x "\$src" \]; then\n'
    r'\s*ln -sfn "\$src" "\$HOME/\.local/bin/beads"\n'
    r'fi', post) is not None,
      'post-create.sh must symlink the beads helper only when executable')
check('src="/workspace/.devcontainer/bin/beads"' in post,
      'post-create.sh must set src to the beads helper path')
check(re.search(r'for c in [^\n]*gh-app-token gh-app drafting beads; do', smoke_body) is not None,
      'run_smoke runtime PATH list must include beads')
check('check "run: beads help" beads --help' in smoke_body,
      'run_smoke must run beads --help')

# --- bd (Beads) runtime checks ---
bd_cmd_list = re.compile(r'for c in [^\n]*\bbd\b[^\n]*; do')
check(bd_cmd_list.search(pre_body) is not None,
      'run_pre_smoke must check bd')
check(bd_cmd_list.search(smoke_body) is not None,
      'run_smoke must check bd')
check('bd_expected="$(arg BD_VERSION)"' in pre_body,
      'run_pre_smoke must parse BD_VERSION')
check("bd version | grep -qF '${bd_expected#v}'" in pre_body,
      'run_pre_smoke must check the bd version')
check('check "run: sudo bd version" sudo -n bd version' in pre_body,
      'run_pre_smoke must run sudo bd version')
check('opencode_expected="$(arg OPENCODE_VERSION)"' in pre_body,
      'run_pre_smoke must parse OPENCODE_VERSION')
opencode_pre_compare = (
    'check_eq "opencode version" "$opencode_expected" '
    '"$(opencode --version | sed -e \'s/^opencode //\' -e \'s/^v//\')"')
check(opencode_pre_compare in pre_body,
      'run_pre_smoke must compare normalized opencode --version '
      'to the OPENCODE_VERSION ARG')
check('bd_expected="$(arg BD_VERSION)"' in smoke_body,
      'run_smoke must parse BD_VERSION')
check("bd version | grep -qF '${bd_expected#v}'" in smoke_body,
      'run_smoke must check the bd version')

smoke_text = (repo / 'test' / 'devcontainer-smoke.sh').read_text()
repo_helper = repo / '.devcontainer' / 'bin' / 'repo'
check(repo_helper.is_file(), '.devcontainer/bin/repo missing')
check(os.access(repo_helper, os.X_OK), '.devcontainer/bin/repo must be executable')
if repo_helper.is_file():
    repo_text = repo_helper.read_text()
    for marker in ('set -euo pipefail',
                   'ROOT="${REPO_ROOT:-/workspace/repos}"',
                   'check >/dev/null',
                   'git-credential',
                   'pr checkout',
                   'git worktree add'):
        check(marker in repo_text, f'repo helper must contain {marker!r}')
    for marker in ('validate_component', 'validate_slug', 'ensure_under',
                   'ensure_root', 'realpath -m', 'warn_clone_config',
                   'readlink -f', 'GITHUB_APP_ENV_FILE',
                   'export GITHUB_APP_ENV_FILE',
                   'opencode/opencode.json'):
        check(marker in repo_text,
              f'repo helper must validate paths and env with {marker!r}')
    for marker in ('repo worktree ../escape', 'repo fork upstream/repo ..',
                   'repo clone ../repo', 'repo pr --detach'):
        check(marker in smoke_text,
              f'smoke test must include the negative repo case {marker!r}')

check('file:///workspace/test-remote.git' in smoke_text,
      'smoke test must clone the hermetic repo remote')
check('repo worktree' in smoke_text, 'smoke test must exercise repo worktree')
if readme_path.is_file():
    check('GITHUB_APP_ENV_FILE' in readme_text,
          'README.md must document GITHUB_APP_ENV_FILE for repo and gh-app-token')
    check('repo helper reads `GITHUB_APP_ENV_FILE` first' in readme_text,
          'README.md must say the repo helper reads GITHUB_APP_ENV_FILE first')

if readme_path.is_file():
    for marker in ('Working with multiple repositories',
                   'repo clone dzmoore/provider-confluent --upstream crossplane-contrib/provider-confluent',
                   'repo switch', 'repo pr', 'repo worktree',
                   'git worktree repair', '/worktrees'):
        check(marker in readme_text, f'README.md missing multi-repo marker {marker!r}')
    check('| `worktrees` |' not in readme_text,
          'README.md persistent volumes table must not list worktrees')
    check('cp -R /tmp/devcontainer-base/.opencode/. .opencode/' in readme_text,
          'README.md copy flow must copy .opencode/')
    check('cp -R /tmp/devcontainer-base/.devcontainer/. .devcontainer/' in readme_text,
          'README.md copy flow must copy .devcontainer/ alongside .opencode/')
    check('degit' not in readme_text
          or 'npx degit dzmoore/devcontainer-base/.opencode .opencode' in readme_text,
          'README.md degit tip must copy .opencode or be absent')

# --- timezone contract ---
container_tz = container_env.get('TZ')
tz_template = '${localEnv:DEVCONTAINER_TZ:America/Los_Angeles}'
check(container_tz == tz_template or (
    container_tz is not None and re.fullmatch(
        r'[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*', str(container_tz)) is not None),
    'containerEnv.TZ must be the DEVCONTAINER_TZ template or an IANA zone name')
check('TZ' not in dc.get('remoteEnv', {}),
      'remoteEnv must not set TZ; use containerEnv.TZ or the image default')

arg_tz = re.search(r'^ARG TZ=(\S+)\s*$', dockerfile, re.M)
check(arg_tz is not None, 'Dockerfile must define ARG TZ')
if arg_tz:
    check(arg_tz.group(1) == 'America/Los_Angeles',
          f'Dockerfile ARG TZ must default to America/Los_Angeles (got {arg_tz.group(1)})')
check(re.search(r'^ENV\s+TZ=\$\{?TZ\}?\s*$', dockerfile, re.M) is not None,
      'Dockerfile must export TZ from the TZ ARG')
if apt_block:
    check(re.search(r'(?m)^\s*tzdata\s*(?:\\\s*)?$', apt_block.group(0)) is not None,
          'Dockerfile apt package block must install tzdata')
check(re.search(r'zone="/usr/share/zoneinfo/\$\{?TZ\}?"', dockerfile) is not None,
      'Dockerfile must assign the zone path to $zone')
check(re.search(r'test\s+-f\s+"?\$\{?zone\}?"?', dockerfile) is not None,
      'Dockerfile must require a regular zone file for TZ')
check(re.search(r'ln\s+-s[nf]{2}\s+"?\$\{?zone\}?"?\s+/etc/localtime',
                dockerfile) is not None,
      'Dockerfile must link /etc/localtime to the configured zone')
check('Invalid TZ' in dockerfile, 'Dockerfile must reject invalid TZ values')
check(re.search(r'head\s+-c\s+4\s+"\$resolved"', dockerfile) is not None,
      'Dockerfile must check the TZif magic header')
check('/usr/share/zoneinfo/*)' in dockerfile,
      'Dockerfile must require the resolved zone inside /usr/share/zoneinfo')
check(re.search(r'printf[^\n]*\$TZ[^\n]*>\s*/etc/timezone', dockerfile) is not None,
      'Dockerfile must write /etc/timezone')

check('# --- timezone ---' in post, 'post-create.sh missing timezone block')
check('Invalid TZ' in post, 'post-create.sh must reject invalid zones')
check('[ ! -f "$zone" ]' in post,
      'post-create.sh must require a regular zone file, not test -e')
check('sudo -n ln -sfn "$zone" /etc/localtime' in post,
      'post-create.sh must apply the zone with sudo -n')
check(re.search(r'head\s+-c\s+4\s+"\$resolved"', post) is not None,
      'post-create.sh must check the TZif magic header')
check('/usr/share/zoneinfo/*)' in post,
      'post-create.sh must require the resolved zone inside /usr/share/zoneinfo')
check(re.search(r'printf[^\n]*\$TZ[^\n]*tee\s+/etc/timezone', post) is not None,
      'post-create.sh must write /etc/timezone')

# --- timezone hardening ---
check('wc -l' in dockerfile,
      'Dockerfile must reject multiline TZ values with wc -l')
check('readlink -f' in dockerfile,
      'Dockerfile must resolve zone targets with readlink -f')
check('TZif' in dockerfile,
      'Dockerfile must require the TZif magic header')
check('localtime|leapseconds|posixrules' in dockerfile,
      'Dockerfile must deny non-zone entries (localtime|leapseconds|posixrules)')

check('[ -d /etc/localtime ]' in post,
      'post-create.sh must refuse to replace a directory /etc/localtime')
check('readlink -f -- "$zone"' in post or 'resolved=' in post,
      'post-create.sh must resolve the zone target with readlink -f -- or resolved=')
check('TZif' in post,
      'post-create.sh must require the TZif magic header')
check('localtime|leapseconds|posixrules' in post,
      'post-create.sh must deny non-zone entries (localtime|leapseconds|posixrules)')

tz_marker = post.find('# --- timezone ---')
for_dir = post.find('for dir in')
check(tz_marker != -1 and for_dir != -1 and tz_marker < for_dir,
      'timezone validation must run before directory creation')
zone_guard = post.find('if [ ! -f "$zone" ]')
check(zone_guard != -1 and for_dir != -1 and zone_guard < for_dir,
      'post-create.sh zone file guard must run before directory creation')
apply_zone = post.find('sudo -n ln -sfn "$zone"')
check(apply_zone != -1 and for_dir != -1 and apply_zone < for_dir,
      'post-create.sh must apply the zone before directory creation')

arg_tz_pos = dockerfile.find('ARG TZ=')
env_tz_pos = dockerfile.find('ENV TZ=')
tzif_pos = dockerfile.find('TZif')
check(arg_tz_pos != -1 and env_tz_pos != -1 and arg_tz_pos < env_tz_pos,
      'Dockerfile ARG TZ= must precede ENV TZ=')
check(env_tz_pos != -1 and tzif_pos != -1 and env_tz_pos < tzif_pos,
      'Dockerfile ENV TZ= must precede the TZif check')

for p in (repo / '.devcontainer').glob('*'):
    if p.is_file():
        text = p.read_text(errors='replace')
        if '/home/vscode' in text or 'vscode:vscode' in text:
            errors.append(f'vscode path/user reference in {p.relative_to(repo)}')

# --- control-plane workflow diagram ---
diagram_src_rel = 'docs/diagrams/control-plane-workflow.excalidraw'
diagram_png_rel = 'docs/diagrams/control-plane-workflow.png'
DIAGRAM_SHAPES = {'rectangle', 'diamond', 'ellipse'}
DIAGRAM_BOUND_CONTAINERS = DIAGRAM_SHAPES | {'arrow'}
DIAGRAM_BG_COLORS = {
    '#a5d8ff', '#b2f2bb', '#ffd43b', '#ffc9c9', '#e9ecef', 'transparent'}
DIAGRAM_MAX_ACTIVE = 24
DIAGRAM_FONT_FAMILY = 5
DIAGRAM_FONT_MIN = 16
DIAGRAM_FONT_MAX = 24


def diagram_is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def diagram_is_font_size(value):
    return (diagram_is_number(value)
            and DIAGRAM_FONT_MIN <= value <= DIAGRAM_FONT_MAX)


def diagram_has_token(text, token):
    pattern = r'(?<![A-Za-z0-9_-])' + re.escape(token) + r'(?![A-Za-z0-9_-])'
    return re.search(pattern, text, re.IGNORECASE) is not None


def diagram_source_errors(raw):
    errs = []
    if isinstance(raw, (bytes, bytearray)):
        try:
            raw = bytes(raw).decode('utf-8')
        except UnicodeDecodeError as exc:
            return [f'diagram source must be UTF-8 JSON: {exc}']
    if not isinstance(raw, str):
        return ['diagram source must be JSON text']
    try:
        data = json.loads(raw)
    except Exception as exc:
        return [f'diagram source is not valid JSON: {exc}']
    if not isinstance(data, dict):
        return ['diagram source top-level value must be an object']
    if data.get('type') != 'excalidraw':
        errs.append(
            f"diagram source type must be 'excalidraw', got {data.get('type')!r}")
    if data.get('version') != 2:
        errs.append(f'diagram source version must be 2, got {data.get("version")!r}')
    app_state = data.get('appState')
    if not isinstance(app_state, dict):
        errs.append('diagram source appState must be an object')
    else:
        view_bg = app_state.get('viewBackgroundColor')
        if not (isinstance(view_bg, str) and view_bg.lower() == '#ffffff'):
            errs.append(
                f'diagram appState viewBackgroundColor must be #ffffff, got {view_bg!r}')
    files = data.get('files')
    if not isinstance(files, dict):
        errs.append('diagram source files must be an object')
    elements = data.get('elements')
    if not isinstance(elements, list):
        errs.append('diagram source elements must be a list')
        return errs

    parsed = []
    seen_ids = set()
    duplicate_ids = set()
    for index, elem in enumerate(elements):
        if not isinstance(elem, dict):
            errs.append(f'diagram element {index} must be an object')
            continue
        elem_id = elem.get('id')
        if not isinstance(elem_id, str) or not elem_id.strip():
            errs.append(f'diagram element {index} missing a non-empty string id')
            continue
        if elem_id in seen_ids and elem_id not in duplicate_ids:
            errs.append(f'diagram contains duplicate element id {elem_id!r}')
            duplicate_ids.add(elem_id)
        seen_ids.add(elem_id)
        if elem.get('isDeleted'):
            errs.append(f'diagram contains deleted tombstone {elem_id!r}')
        parsed.append(elem)

    active = [e for e in parsed if not e.get('isDeleted')]
    if len(active) > DIAGRAM_MAX_ACTIVE:
        errs.append(
            f'diagram has {len(active)} active elements, max {DIAGRAM_MAX_ACTIVE}')
    by_id = {e['id']: e for e in active}

    for elem in active:
        bound = elem.get('boundElements')
        if bound is not None and not isinstance(bound, list):
            errs.append(
                f'diagram element {elem["id"]!r} boundElements must be a list or null')
        elif isinstance(bound, list) and any(not isinstance(item, dict) for item in bound):
            errs.append(
                f'diagram element {elem["id"]!r} boundElements entries must be objects')

    def bound_entries(elem):
        bound = elem.get('boundElements')
        if not isinstance(bound, list):
            return []
        return [item for item in bound if isinstance(item, dict)]

    shapes = [e for e in active if e.get('type') in DIAGRAM_SHAPES]
    texts = [e for e in active if e.get('type') == 'text']
    arrows = [e for e in active if e.get('type') == 'arrow']
    text_by_id = {t['id']: t for t in texts}

    def arrow_labels(arrow):
        aid = arrow['id']
        return [
            label for label in texts
            if label.get('containerId') == aid
            and isinstance(label.get('text'), str)
            and any(entry.get('type') == 'text' and entry.get('id') == label['id']
                    for entry in bound_entries(arrow))
        ]

    def shape_label_text(shape):
        sid = shape['id']
        return '\n'.join(
            label.get('text') for label in texts
            if label.get('containerId') == sid
            and isinstance(label.get('text'), str))

    for text_elem in texts:
        tid = text_elem['id']
        text_value = text_elem.get('text')
        if not isinstance(text_value, str) or not text_value.strip():
            errs.append(f'diagram text {tid!r} must have non-empty text')
        font_family = text_elem.get('fontFamily')
        if not (diagram_is_number(font_family)
                and font_family == DIAGRAM_FONT_FAMILY):
            errs.append(
                f'diagram text {tid!r} fontFamily must be {DIAGRAM_FONT_FAMILY}, got {font_family!r}')
        font_size = text_elem.get('fontSize')
        if not diagram_is_font_size(font_size):
            errs.append(
                f'diagram text {tid!r} fontSize must be {DIAGRAM_FONT_MIN}-{DIAGRAM_FONT_MAX}, got {font_size!r}')

    for shape in shapes:
        sid = shape['id']
        if 'text' in shape:
            errs.append(
                f'diagram shape {sid!r} must not carry an inline text property')
        entries = bound_entries(shape)
        listed_text_ids = [
            entry.get('id') for entry in entries if entry.get('type') == 'text']
        container_texts = [t for t in texts if t.get('containerId') == sid]
        if len(container_texts) != 1:
            errs.append(
                f'diagram shape {sid!r} must have exactly one bound text element, found {len(container_texts)}')
        if len(listed_text_ids) != 1:
            errs.append(
                f'diagram shape {sid!r} boundElements must list exactly one bound text element, found {len(listed_text_ids)}')
        for listed_id in listed_text_ids:
            listed_text = (text_by_id.get(listed_id)
                           if isinstance(listed_id, str) else None)
            if listed_text is None:
                errs.append(
                    f'diagram shape {sid!r} boundElements lists missing text {listed_id!r}')
            elif listed_text.get('containerId') != sid:
                errs.append(
                    f'diagram shape {sid!r} boundElements text {listed_id!r} has a non-reciprocal containerId')
        if len(container_texts) == 1 and len(listed_text_ids) == 1:
            if container_texts[0]['id'] != listed_text_ids[0]:
                errs.append(
                    f'diagram shape {sid!r} label {container_texts[0]["id"]!r} is not reciprocal with boundElements text {listed_text_ids[0]!r}')

    for arrow in arrows:
        aid = arrow['id']
        stroke = arrow.get('strokeColor')
        if not (isinstance(stroke, str) and stroke.lower() == '#1e1e1e'):
            errs.append(
                f'diagram arrow {aid!r} strokeColor must be #1e1e1e, got {stroke!r}')
        roughness = arrow.get('roughness')
        if not (diagram_is_number(roughness) and roughness == 1):
            errs.append(
                f'diagram arrow {aid!r} roughness must be 1, got {roughness!r}')
        stroke_width = arrow.get('strokeWidth')
        if not (diagram_is_number(stroke_width) and stroke_width == 2):
            errs.append(
                f'diagram arrow {aid!r} strokeWidth must be 2, got {stroke_width!r}')
        points = arrow.get('points')
        if not isinstance(points, list) or len(points) < 2:
            errs.append(f'diagram arrow {aid!r} must have at least two points')
        else:
            first = points[0]
            if not (isinstance(first, (list, tuple)) and len(first) == 2
                    and all(diagram_is_number(v) and v == 0 for v in first)):
                errs.append(
                    f'diagram arrow {aid!r} points must start with numeric [0, 0], got {first!r}')
        for field in ('startBinding', 'endBinding'):
            binding = arrow.get(field)
            target_id = binding.get('elementId') if isinstance(binding, dict) else None
            if not isinstance(target_id, str) or not target_id:
                errs.append(f'diagram arrow {aid!r} missing {field} elementId')
                continue
            if target_id not in by_id:
                errs.append(
                    f'diagram arrow {aid!r} {field} references unknown element {target_id!r}')
                continue
            target = by_id[target_id]
            if target.get('type') not in DIAGRAM_SHAPES:
                errs.append(
                    f'diagram arrow {aid!r} {field} must bind to an active non-arrow shape, got {target.get("type")!r}')
                continue
            if not any(entry.get('type') == 'arrow' and entry.get('id') == aid
                       for entry in bound_entries(target)):
                errs.append(
                    f'diagram arrow {aid!r} must be listed in {field} shape {target_id!r} boundElements')
        for entry in bound_entries(arrow):
            if entry.get('type') != 'text':
                continue
            label_id = entry.get('id')
            label = text_by_id.get(label_id) if isinstance(label_id, str) else None
            if label is None:
                errs.append(
                    f'diagram arrow {aid!r} boundElements lists missing text {label_id!r}')
            elif label.get('containerId') != aid:
                errs.append(
                    f'diagram arrow {aid!r} boundElements lists text {label_id!r} with a non-reciprocal containerId')

    for text_elem in texts:
        tid = text_elem['id']
        container_id = text_elem.get('containerId')
        if not isinstance(container_id, str) or not container_id:
            errs.append(
                f'diagram text {tid!r} must be bound to a shape or arrow, got containerId {container_id!r}')
            continue
        container = by_id.get(container_id)
        if container is None:
            errs.append(
                f'diagram text {tid!r} must be bound to an active shape or arrow, containerId {container_id!r} is unknown')
            continue
        container_type = container.get('type')
        if container_type in DIAGRAM_SHAPES:
            if not any(entry.get('type') == 'text' and entry.get('id') == tid
                       for entry in bound_entries(container)):
                errs.append(
                    f'diagram text {tid!r} must be listed in shape {container_id!r} boundElements')
        elif container_type == 'arrow':
            if not any(entry.get('type') == 'text' and entry.get('id') == tid
                       for entry in bound_entries(container)):
                errs.append(
                    f'diagram arrow label {tid!r} must be listed in arrow {container_id!r} boundElements')
            label_position = text_elem.get('labelPosition')
            if not (diagram_is_number(label_position) and label_position == 0.5):
                errs.append(
                    f'diagram arrow label {tid!r} labelPosition must be 0.5, got {label_position!r}')
        else:
            errs.append(
                f'diagram text {tid!r} must be bound to a shape or arrow, got container type {container_type!r}')

    outgoing_from_diamond = {}
    for arrow in arrows:
        start = arrow.get('startBinding')
        end = arrow.get('endBinding')
        start_id = start.get('elementId') if isinstance(start, dict) else None
        end_id = end.get('elementId') if isinstance(end, dict) else None
        if not isinstance(start_id, str) or not isinstance(end_id, str):
            continue
        start_target = by_id.get(start_id)
        end_target = by_id.get(end_id)
        if (start_target is not None and start_target.get('type') == 'diamond'
                and end_target is not None
                and end_target.get('type') in DIAGRAM_SHAPES):
            outgoing_from_diamond[start_id] = (
                outgoing_from_diamond.get(start_id, 0) + 1)
    if not any(count >= 2 for count in outgoing_from_diamond.values()):
        errs.append(
            'diagram must have at least one diamond with at least two outgoing bound arrows')

    boxes = []
    for shape in shapes:
        sid = shape['id']
        values = [shape.get(key) for key in ('x', 'y', 'width', 'height')]
        if (not all(diagram_is_number(v) for v in values)
                or values[2] <= 0 or values[3] <= 0):
            errs.append(
                f'diagram shape {sid!r} must have numeric x, y, width, height with positive size')
            continue
        boxes.append((sid, values[0], values[1], values[2], values[3]))
    for i in range(len(boxes)):
        sid_a, ax, ay, aw, ah = boxes[i]
        for j in range(i + 1, len(boxes)):
            sid_b, bx, by, bw, bh = boxes[j]
            if ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah:
                errs.append(f'diagram shapes {sid_a!r} and {sid_b!r} overlap')

    for shape in shapes:
        sid = shape['id']
        background = shape.get('backgroundColor')
        if not (isinstance(background, str)
                and background.lower() in DIAGRAM_BG_COLORS):
            errs.append(
                f'diagram shape {sid!r} backgroundColor must use the palette, got {background!r}')
        fill_style = shape.get('fillStyle')
        if fill_style != 'solid':
            errs.append(
                f'diagram shape {sid!r} fillStyle must be solid, got {fill_style!r}')
        stroke = shape.get('strokeColor')
        if not (isinstance(stroke, str) and stroke.lower() == '#1e1e1e'):
            errs.append(
                f'diagram shape {sid!r} strokeColor must be #1e1e1e, got {stroke!r}')
        roughness = shape.get('roughness')
        if not (diagram_is_number(roughness) and roughness == 1):
            errs.append(
                f'diagram shape {sid!r} roughness must be 1, got {roughness!r}')
        stroke_width = shape.get('strokeWidth')
        if not (diagram_is_number(stroke_width) and stroke_width == 2):
            errs.append(
                f'diagram shape {sid!r} strokeWidth must be 2, got {stroke_width!r}')

    bound_texts = [
        t for t in texts
        if isinstance(t.get('containerId'), str)
        and by_id.get(t['containerId'], {}).get('type') in DIAGRAM_BOUND_CONTAINERS
    ]
    bound_label_text = '\n'.join(
        t.get('text') for t in bound_texts if isinstance(t.get('text'), str))
    for token in ('OpenSpec', 'Beads', 'design', 'implementer',
                  'design-intelligent', 'implementer-intelligent',
                  'override', 'validator', 'copy-writer', 'security-reviewer',
                  'PASS'):
        if not diagram_has_token(bound_label_text, token):
            errs.append(
                f'diagram bound labels missing semantic token {token!r}')
    if not re.search(r'(?<![A-Za-z0-9_])(?:complexity|risk)(?![A-Za-z0-9_])',
                     bound_label_text, re.IGNORECASE):
        errs.append(
            "diagram bound labels missing semantic token 'complexity' or 'risk'")

    decision_missing = None
    for diamond in (shape for shape in shapes if shape.get('type') == 'diamond'):
        branch_labels = []
        for arrow in arrows:
            start = arrow.get('startBinding')
            end = arrow.get('endBinding')
            start_id = start.get('elementId') if isinstance(start, dict) else None
            end_id = end.get('elementId') if isinstance(end, dict) else None
            if start_id != diamond['id']:
                continue
            end_target = by_id.get(end_id) if isinstance(end_id, str) else None
            if (end_target is None
                    or end_target.get('type') not in DIAGRAM_SHAPES):
                continue
            branch_labels.extend(
                ' '.join(label['text'].split()).lower()
                for label in arrow_labels(arrow))
        missing = [
            branch for branch in ('no (default)', 'yes')
            if branch not in branch_labels
        ]
        if not missing:
            decision_missing = []
            break
        if decision_missing is None or len(missing) < len(decision_missing):
            decision_missing = missing
    if decision_missing is None:
        decision_missing = ['no (default)', 'yes']
    if decision_missing:
        missing_text = ', '.join(repr(branch) for branch in decision_missing)
        errs.append(
            "diagram decision diamond outgoing arrows must carry bound labels "
            f"'no (default)' and 'yes' (missing {missing_text})")

    validator_shape_ids = {
        shape['id'] for shape in shapes
        if diagram_has_token(shape_label_text(shape), 'validator')}
    gate_shape_ids = {
        shape['id'] for shape in shapes
        if (diagram_has_token(shape_label_text(shape), 'copy-writer')
            or diagram_has_token(shape_label_text(shape), 'security-reviewer'))}
    pass_arrow_found = False
    for arrow in arrows:
        start = arrow.get('startBinding')
        end = arrow.get('endBinding')
        start_id = start.get('elementId') if isinstance(start, dict) else None
        end_id = end.get('elementId') if isinstance(end, dict) else None
        if (not isinstance(start_id, str) or not isinstance(end_id, str)
                or start_id not in validator_shape_ids
                or end_id not in gate_shape_ids):
            continue
        if any(diagram_has_token(label['text'], 'PASS')
               for label in arrow_labels(arrow)):
            pass_arrow_found = True
            break
    if not pass_arrow_found:
        errs.append(
            'diagram must include a validator-to-gates arrow with a bound text label containing PASS')

    rework_found = False
    for arrow in arrows:
        if arrow.get('strokeStyle') != 'dashed':
            continue
        start = arrow.get('startBinding')
        end = arrow.get('endBinding')
        start_id = start.get('elementId') if isinstance(start, dict) else None
        end_id = end.get('elementId') if isinstance(end, dict) else None
        start_target = by_id.get(start_id) if isinstance(start_id, str) else None
        end_target = by_id.get(end_id) if isinstance(end_id, str) else None
        if (start_target is None or start_target.get('type') not in DIAGRAM_SHAPES
                or end_target is None
                or end_target.get('type') not in DIAGRAM_SHAPES):
            continue
        if any(diagram_has_token(label['text'], 'fail')
               and diagram_has_token(label['text'], 'rework')
               for label in arrow_labels(arrow)):
            rework_found = True
            break
    if not rework_found:
        errs.append(
            'diagram must include a dashed FAIL/rework arrow labeled and bound at both ends')

    return errs


def diagram_png_errors(raw):
    if not isinstance(raw, (bytes, bytearray)):
        return ['diagram PNG must be bytes']
    data = bytes(raw)
    signature = b'\x89PNG\r\n\x1a\n'
    if len(data) < 24:
        return ['diagram PNG is too short to contain a signature and IHDR header']
    errs = []
    if data[:8] != signature:
        errs.append('diagram PNG signature must be \\x89PNG\\r\\n\\x1a\\n')
    if data[12:16] != b'IHDR':
        errs.append('diagram PNG must have an IHDR chunk at bytes 12:16')
    width = int.from_bytes(data[16:20], 'big')
    height = int.from_bytes(data[20:24], 'big')
    if width <= 0 or height <= 0:
        errs.append(
            f'diagram PNG dimensions must be positive, got {width}x{height}')
    return errs


def diagram_file_errors(path, rel):
    if path.is_symlink():
        return [f'{rel} must be a regular file, not a symlink']
    if not path.exists():
        return [f'{rel} missing']
    if not path.is_file():
        return [f'{rel} must be a regular file']
    return []


def diagram_artifact_errors(repo_path):
    errs = []
    src_path = repo_path / diagram_src_rel
    png_path = repo_path / diagram_png_rel
    src_file_errors = diagram_file_errors(src_path, diagram_src_rel)
    errs.extend(src_file_errors)
    if not src_file_errors:
        try:
            source_raw = src_path.read_bytes()
        except OSError as exc:
            errs.append(f'{diagram_src_rel} could not be read: {exc}')
        else:
            if not source_raw:
                errs.append(f'{diagram_src_rel} must not be empty')
            else:
                errs.extend(
                    f'{diagram_src_rel}: {msg}'
                    for msg in diagram_source_errors(source_raw))
    png_file_errors = diagram_file_errors(png_path, diagram_png_rel)
    errs.extend(png_file_errors)
    if not png_file_errors:
        try:
            png_raw = png_path.read_bytes()
        except OSError as exc:
            errs.append(f'{diagram_png_rel} could not be read: {exc}')
        else:
            if len(png_raw) <= 1000:
                errs.append(
                    f'{diagram_png_rel} must be larger than 1000 bytes, got {len(png_raw)}')
            errs.extend(
                f'{diagram_png_rel}: {msg}'
                for msg in diagram_png_errors(png_raw))
    return errs


DIAGRAM_README_HEADING = 'Control plane and agent workflow'
DIAGRAM_MARKDOWN_IMAGE_RE = re.compile(
    r'!\[[^\]]*\]\(\s*([^)\s]+)(?:\s+[^)]*)?\s*\)')
DIAGRAM_MARKDOWN_LINK_RE = re.compile(
    r'(?<!!)\[[^\]]*\]\(\s*([^)\s]+)(?:\s+[^)]*)?\s*\)')


def diagram_readme_errors(readme_text):
    errs = []
    section = section_text(readme_text, DIAGRAM_README_HEADING)
    if section is None:
        return [f'README.md missing the {DIAGRAM_README_HEADING} section']
    section_images = [
        m.group(1) for m in DIAGRAM_MARKDOWN_IMAGE_RE.finditer(section)]
    section_links = [
        m.group(1) for m in DIAGRAM_MARKDOWN_LINK_RE.finditer(section)]
    if diagram_png_rel not in section_images:
        errs.append(
            f'README.md {DIAGRAM_README_HEADING} section must embed '
            f'{diagram_png_rel} as a Markdown image')
    if diagram_src_rel not in section_links:
        errs.append(
            f'README.md {DIAGRAM_README_HEADING} section must link '
            f'{diagram_src_rel}')
    all_images = [
        m.group(1) for m in DIAGRAM_MARKDOWN_IMAGE_RE.finditer(readme_text)]
    if any('.excalidraw' in target.lower() for target in all_images):
        errs.append(
            'README.md must not embed a .excalidraw source as a Markdown image')
    quick_start = find_heading(readme_text, 'Quick start')
    png_images = [
        m for m in DIAGRAM_MARKDOWN_IMAGE_RE.finditer(readme_text)
        if m.group(1) == diagram_png_rel]
    if quick_start is None:
        errs.append('README.md missing the Quick start section')
    elif png_images and not any(m.start() > quick_start.end() for m in png_images):
        errs.append(
            f'README.md must place the {diagram_png_rel} image after the '
            'Quick start heading')
    return errs


def diagram_readme_self_tests():
    failures = []

    def expect_rejection(name, errs, needle):
        if not errs:
            failures.append(f'{name}: expected rejection, got no errors')
        elif not any(needle.lower() in str(err).lower() for err in errs):
            failures.append(
                f'{name}: expected error containing {needle!r}, got {errs!r}')

    image = f'![Control-plane workflow diagram]({diagram_png_rel})'
    link = f'[Editable Excalidraw source]({diagram_src_rel})'
    valid = (
        '## Quick start\n\n'
        f'### {DIAGRAM_README_HEADING}\n\n'
        f'{image}\n\n'
        f'{link}\n'
    )
    valid_errors = diagram_readme_errors(valid)
    if valid_errors:
        failures.append(
            f'valid README fixture: expected no errors, got {valid_errors!r}')

    outside = (
        '## Quick start\n\n'
        f'### {DIAGRAM_README_HEADING}\n\n'
        'No diagram here.\n\n'
        '### Other section\n\n'
        f'{image}\n\n'
        f'{link}\n'
    )
    outside_errors = diagram_readme_errors(outside)
    expect_rejection(
        'image outside section', outside_errors, 'must embed')
    expect_rejection(
        'source link outside section', outside_errors, 'must link')

    missing_link = (
        '## Quick start\n\n'
        f'### {DIAGRAM_README_HEADING}\n\n'
        f'{image}\n'
    )
    expect_rejection(
        'missing source link', diagram_readme_errors(missing_link),
        'must link')

    embedded_source = (
        '## Quick start\n\n'
        f'### {DIAGRAM_README_HEADING}\n\n'
        f'{image}\n\n'
        f'![Workflow source]({diagram_src_rel})\n\n'
        f'{link}\n'
    )
    expect_rejection(
        'embedded excalidraw image', diagram_readme_errors(embedded_source),
        'must not embed')

    png_before_quick_start = (
        f'### {DIAGRAM_README_HEADING}\n\n'
        f'{image}\n\n'
        f'{link}\n\n'
        '## Quick start\n'
    )
    expect_rejection(
        'image before Quick start',
        diagram_readme_errors(png_before_quick_start),
        'after the Quick start')
    return failures


def diagram_valid_fixture():
    def shape_pair(sid, kind, x, y, width, height, background,
                   label_id, label_text, arrow_ids=()):
        shape_elem = {
            'id': sid,
            'type': kind,
            'x': x,
            'y': y,
            'width': width,
            'height': height,
            'angle': 0,
            'strokeColor': '#1e1e1e',
            'backgroundColor': background,
            'fillStyle': 'solid',
            'strokeWidth': 2,
            'strokeStyle': 'solid',
            'roughness': 1,
            'opacity': 100,
            'groupIds': [],
            'frameId': None,
            'roundness': {'type': 3} if kind == 'rectangle' else None,
            'boundElements': [{'type': 'text', 'id': label_id}]
                              + [{'type': 'arrow', 'id': aid} for aid in arrow_ids],
            'updated': 1706659200000,
            'link': None,
            'locked': False,
            'isDeleted': False,
        }
        label_elem = {
            'id': label_id,
            'type': 'text',
            'x': x + 10,
            'y': y + 10,
            'width': width - 20,
            'height': height - 20,
            'angle': 0,
            'strokeColor': '#1e1e1e',
            'backgroundColor': 'transparent',
            'fillStyle': 'solid',
            'strokeWidth': 2,
            'strokeStyle': 'solid',
            'roughness': 1,
            'opacity': 100,
            'groupIds': [],
            'frameId': None,
            'roundness': None,
            'boundElements': None,
            'updated': 1706659200000,
            'link': None,
            'locked': False,
            'isDeleted': False,
            'text': label_text,
            'originalText': label_text,
            'fontSize': 18,
            'fontFamily': 5,
            'textAlign': 'center',
            'verticalAlign': 'middle',
            'containerId': sid,
            'lineHeight': 1.25,
            'baseline': 18,
        }
        return [shape_elem, label_elem]

    def arrow_pair(aid, start_id, end_id, label=None, dashed=False):
        arrow_elem = {
            'id': aid,
            'type': 'arrow',
            'x': 0,
            'y': 0,
            'width': 0,
            'height': 100,
            'angle': 0,
            'strokeColor': '#1e1e1e',
            'backgroundColor': 'transparent',
            'fillStyle': 'solid',
            'strokeWidth': 2,
            'strokeStyle': 'dashed' if dashed else 'solid',
            'roughness': 1,
            'opacity': 100,
            'groupIds': [],
            'frameId': None,
            'roundness': {'type': 2},
            'boundElements': ([{'type': 'text', 'id': f'{aid}-label'}]
                              if label is not None else None),
            'updated': 1706659200000,
            'link': None,
            'locked': False,
            'isDeleted': False,
            'points': [[0, 0], [0, 100]],
            'lastCommittedPoint': None,
            'startBinding': {
                'elementId': start_id, 'mode': 'orbit', 'fixedPoint': [0.5, 1]},
            'endBinding': {
                'elementId': end_id, 'mode': 'orbit', 'fixedPoint': [0.5, 0]},
            'startArrowhead': None,
            'endArrowhead': 'arrow',
        }
        elems = [arrow_elem]
        if label is not None:
            elems.append({
                'id': f'{aid}-label',
                'type': 'text',
                'x': 0,
                'y': 0,
                'width': 120,
                'height': 24,
                'angle': 0,
                'strokeColor': '#1e1e1e',
                'backgroundColor': 'transparent',
                'fillStyle': 'solid',
                'strokeWidth': 2,
                'strokeStyle': 'solid',
                'roughness': 1,
                'opacity': 100,
                'groupIds': [],
                'frameId': None,
                'roundness': None,
                'boundElements': None,
                'updated': 1706659200000,
                'link': None,
                'locked': False,
                'isDeleted': False,
                'text': label,
                'originalText': label,
                'fontSize': 16,
                'fontFamily': 5,
                'textAlign': 'center',
                'verticalAlign': 'middle',
                'containerId': aid,
                'lineHeight': 1.25,
                'baseline': 15,
                'labelPosition': 0.5,
            })
        return elems

    elements = []
    elements += shape_pair(
        'plan', 'rectangle', 40, 40, 260, 100, '#a5d8ff',
        'plan-label', 'Orchestrator plans OpenSpec change and Beads issues',
        ('plan-to-decision',))
    elements += shape_pair(
        'decision', 'diamond', 380, 30, 220, 140, '#ffd43b',
        'decision-label', 'Tier decision: override or complexity/risk guard',
        ('plan-to-decision', 'decision-to-economical', 'decision-to-intelligent'))
    elements += shape_pair(
        'economical', 'rectangle', 40, 240, 260, 100, '#b2f2bb',
        'economical-label', 'Economical workers: design and implementer',
        ('decision-to-economical', 'economical-to-validator', 'validator-rework'))
    elements += shape_pair(
        'intelligent', 'rectangle', 380, 240, 300, 100, '#b2f2bb',
        'intelligent-label',
        'Intelligent workers: design-intelligent and implementer-intelligent',
        ('decision-to-intelligent', 'intelligent-to-validator'))
    elements += shape_pair(
        'validator', 'rectangle', 40, 420, 320, 100, '#e9ecef',
        'validator-label', 'validator: PASS closes Beads; FAIL reworks',
        ('economical-to-validator', 'intelligent-to-validator',
         'validator-to-gates', 'validator-rework'))
    elements += shape_pair(
        'gates', 'rectangle', 440, 420, 300, 100, '#ffc9c9',
        'gates-label', 'Gates: copy-writer then security-reviewer',
        ('validator-to-gates',))
    elements += arrow_pair('plan-to-decision', 'plan', 'decision')
    elements += arrow_pair(
        'decision-to-economical', 'decision', 'economical', 'no (default)')
    elements += arrow_pair(
        'decision-to-intelligent', 'decision', 'intelligent', 'yes')
    elements += arrow_pair(
        'economical-to-validator', 'economical', 'validator')
    elements += arrow_pair(
        'intelligent-to-validator', 'intelligent', 'validator')
    elements += arrow_pair(
        'validator-to-gates', 'validator', 'gates', 'PASS')
    elements += arrow_pair(
        'validator-rework', 'validator', 'economical',
        'validator FAIL: rework', dashed=True)
    return {
        'type': 'excalidraw',
        'version': 2,
        'source': 'https://excalidraw.com',
        'elements': elements,
        'appState': {'viewBackgroundColor': '#ffffff', 'gridSize': 20},
        'files': {},
    }


def diagram_png_fixture(width=640, height=400):
    return (b'\x89PNG\r\n\x1a\n'
            + (13).to_bytes(4, 'big')
            + b'IHDR'
            + width.to_bytes(4, 'big')
            + height.to_bytes(4, 'big')
            + b'\x08\x06\x00\x00\x00'
            + b'\x00\x00\x00\x00')


def diagram_checker_self_tests():
    failures = []

    def expect_rejection(name, errs, needle):
        if not errs:
            failures.append(f'{name}: expected rejection, got no errors')
        elif not any(needle.lower() in str(err).lower() for err in errs):
            failures.append(
                f'{name}: expected error containing {needle!r}, got {errs!r}')

    def source_for(data):
        return diagram_source_errors(json.dumps(data).encode('utf-8'))

    def drop_arrow_label(fixture, arrow_id, label_id):
        fixture['elements'] = [
            elem for elem in fixture['elements']
            if not (elem.get('type') == 'text' and elem.get('id') == label_id)
        ]
        for elem in fixture['elements']:
            if elem.get('id') == arrow_id:
                kept = [
                    entry for entry in (elem.get('boundElements') or [])
                    if not (entry.get('type') == 'text'
                            and entry.get('id') == label_id)
                ]
                elem['boundElements'] = kept or None

    base = diagram_valid_fixture()
    base_errors = source_for(base)
    if base_errors:
        failures.append(f'valid fixture: expected no errors, got {base_errors!r}')
    png = diagram_png_fixture()
    png_errors = diagram_png_errors(png)
    if png_errors:
        failures.append(f'valid PNG fixture: expected no errors, got {png_errors!r}')

    expect_rejection('bad JSON', diagram_source_errors(b'{"type":'), 'valid JSON')
    bad_envelope = diagram_valid_fixture()
    bad_envelope['type'] = 'drawing'
    bad_envelope['version'] = 1
    bad_envelope_errors = source_for(bad_envelope)
    expect_rejection('bad envelope type', bad_envelope_errors, 'type')
    expect_rejection('bad envelope version', bad_envelope_errors, 'version')

    duplicate = diagram_valid_fixture()
    duplicate['elements'].append(
        json.loads(json.dumps(duplicate['elements'][0])))
    expect_rejection('duplicate IDs', source_for(duplicate), 'duplicate')

    over_limit = diagram_valid_fixture()
    for extra in (1, 2):
        over_limit['elements'].append(
            {'id': f'extra-line-{extra}', 'type': 'line'})
    expect_rejection(
        '>24 active elements', source_for(over_limit), 'active elements')

    missing_label = diagram_valid_fixture()
    missing_label['elements'] = [
        e for e in missing_label['elements'] if e.get('id') != 'plan-label']
    for elem in missing_label['elements']:
        if elem.get('id') == 'plan':
            elem['boundElements'] = [
                entry for entry in (elem.get('boundElements') or [])
                if entry.get('id') != 'plan-label']
    expect_rejection('missing bound label', source_for(missing_label), 'bound text')

    wrong_font = diagram_valid_fixture()
    for elem in wrong_font['elements']:
        if elem.get('id') == 'plan-label':
            elem['fontFamily'] = 1
    expect_rejection('wrong font', source_for(wrong_font), 'fontFamily')

    wrong_size = diagram_valid_fixture()
    for elem in wrong_size['elements']:
        if elem.get('id') == 'plan-label':
            elem['fontSize'] = 40
    expect_rejection('wrong font size', source_for(wrong_size), 'fontSize')

    missing_binding = diagram_valid_fixture()
    for elem in missing_binding['elements']:
        if elem.get('id') == 'plan-to-decision':
            elem.pop('startBinding', None)
    expect_rejection(
        'missing arrow binding', source_for(missing_binding), 'startBinding')

    overlap = diagram_valid_fixture()
    for elem in overlap['elements']:
        if elem.get('id') == 'economical':
            elem['y'] = 100
    expect_rejection('overlapping boxes', source_for(overlap), 'overlap')

    bad_palette = diagram_valid_fixture()
    for elem in bad_palette['elements']:
        if elem.get('id') == 'plan':
            elem['backgroundColor'] = '#ff00ff'
    expect_rejection('bad palette', source_for(bad_palette), 'palette')

    bad_canvas = diagram_valid_fixture()
    bad_canvas['appState']['viewBackgroundColor'] = '#000000'
    expect_rejection(
        'bad canvas background', source_for(bad_canvas), 'viewBackgroundColor')

    no_rework = diagram_valid_fixture()
    for elem in no_rework['elements']:
        if elem.get('id') == 'validator-rework':
            elem['strokeStyle'] = 'solid'
    expect_rejection('missing dashed rework path', source_for(no_rework), 'dashed')

    missing_marker = diagram_valid_fixture()
    for elem in missing_marker['elements']:
        if elem.get('id') == 'gates-label':
            elem['text'] = 'Gates: copy-writer'
    expect_rejection(
        'missing semantic marker', source_for(missing_marker), 'security-reviewer')

    hyphen_siblings = diagram_valid_fixture()
    for elem in hyphen_siblings['elements']:
        if elem.get('id') == 'economical-label':
            elem['text'] = 'Economical workers'
    hyphen_errors = source_for(hyphen_siblings)
    expect_rejection('design token boundary', hyphen_errors, "'design'")
    expect_rejection('implementer token boundary', hyphen_errors, "'implementer'")

    missing_pass_arrow = diagram_valid_fixture()
    drop_arrow_label(
        missing_pass_arrow, 'validator-to-gates', 'validator-to-gates-label')
    expect_rejection(
        'missing PASS arrow label', source_for(missing_pass_arrow),
        'validator-to-gates arrow with a bound text label containing PASS')

    missing_no_label = diagram_valid_fixture()
    drop_arrow_label(
        missing_no_label, 'decision-to-economical',
        'decision-to-economical-label')
    expect_rejection(
        'missing no/default arrow label', source_for(missing_no_label),
        "missing 'no (default)'")

    missing_yes_label = diagram_valid_fixture()
    drop_arrow_label(
        missing_yes_label, 'decision-to-intelligent',
        'decision-to-intelligent-label')
    expect_rejection(
        'missing yes arrow label', source_for(missing_yes_label),
        "missing 'yes'")

    bad_arrow_stroke = diagram_valid_fixture()
    for elem in bad_arrow_stroke['elements']:
        if elem.get('id') == 'plan-to-decision':
            elem['strokeColor'] = '#ff0000'
    expect_rejection(
        'bad arrow strokeColor', source_for(bad_arrow_stroke),
        "arrow 'plan-to-decision' strokeColor")

    bad_arrow_roughness = diagram_valid_fixture()
    for elem in bad_arrow_roughness['elements']:
        if elem.get('id') == 'plan-to-decision':
            elem['roughness'] = 2
    expect_rejection(
        'wrong arrow roughness', source_for(bad_arrow_roughness),
        "arrow 'plan-to-decision' roughness")

    bad_arrow_width = diagram_valid_fixture()
    for elem in bad_arrow_width['elements']:
        if elem.get('id') == 'plan-to-decision':
            elem['strokeWidth'] = 4
    expect_rejection(
        'wrong arrow strokeWidth', source_for(bad_arrow_width),
        "arrow 'plan-to-decision' strokeWidth")

    bad_fill_style = diagram_valid_fixture()
    for elem in bad_fill_style['elements']:
        if elem.get('id') == 'plan':
            elem['fillStyle'] = 'hachure'
    expect_rejection(
        'wrong shape fillStyle', source_for(bad_fill_style),
        "shape 'plan' fillStyle")

    bad_png = b'\x00' * 8 + diagram_png_fixture()[8:]
    expect_rejection('bad PNG signature', diagram_png_errors(bad_png), 'signature')

    return failures


diagram_self_test_failures = diagram_checker_self_tests()
if diagram_self_test_failures:
    for failure in diagram_self_test_failures:
        errors.append(f'diagram checker self-test: {failure}')
else:
    print('PASS: diagram checker fault self-tests')
errors.extend(diagram_artifact_errors(repo))
diagram_readme_self_test_failures = diagram_readme_self_tests()
if diagram_readme_self_test_failures:
    for failure in diagram_readme_self_test_failures:
        errors.append(f'diagram README checker self-test: {failure}')
else:
    print('PASS: diagram README checker self-tests')
errors.extend(diagram_readme_errors(readme_text))
for rel in (diagram_png_rel, diagram_src_rel):
    target = repo / rel
    check(target.is_file() and not target.is_symlink(),
          f'README.md diagram target {rel} must be an existing regular file')

if errors:
    for e in errors:
        print(f'FAIL: {e}')
    sys.exit(1)
print('PASS: static contract')
PY
  say "T1c agent roster"
  python3 - "$REPO" <<'PY'
import fnmatch, json, os, pathlib, re, subprocess, sys
repo = pathlib.Path(sys.argv[1])
agents_dir = repo / '.opencode' / 'agents'
skills_dir = repo / '.opencode' / 'skills'
errors = []

def check(cond, msg):
    if not cond:
        errors.append(msg)

agents = ['orchestrator', 'research', 'copy-writer', 'design',
          'design-intelligent', 'rubber-duck', 'task-enumerator',
          'implementer', 'implementer-intelligent', 'validator',
          'security-reviewer']
agent_models = {
    'orchestrator': 'opencode-go/glm-5.3-flash',
    'research': 'opencode-go/deepseek-v4.1-flash',
    'copy-writer': 'opencode-go/deepseek-v4.1-flash',
    'design': 'opencode-go/deepseek-v4.1-flash#max',
    'design-intelligent': 'opencode-go/kimi-k3.2-flash#max',
    'rubber-duck': 'opencode-go/deepseek-v4.1-flash',
    'task-enumerator': 'opencode-go/deepseek-v4.1-flash',
    'implementer': 'opencode-go/deepseek-v4.1-flash#max',
    'implementer-intelligent': 'opencode-go/kimi-k3.2-flash#max',
    'validator': 'opencode-go/deepseek-v4.1-flash',
    'security-reviewer': 'opencode-go/deepseek-v4.1-flash',
}
check(len(agents) == 11 and len(set(agents)) == 11,
      f'agent roster must list 11 unique agents, got {len(agents)}')
check(agents[0] == 'orchestrator', 'agent roster must list orchestrator first')
agent_files = {path.stem for path in agents_dir.glob('*.md')}
check(agent_files == set(agent_models),
      'every .opencode/agents/*.md file must be in the model roster: '
      f'unmodelled={sorted(agent_files - set(agent_models))} '
      f'missing={sorted(set(agent_models) - agent_files)}')
read_only = ('design', 'design-intelligent', 'rubber-duck', 'task-enumerator',
             'validator', 'security-reviewer')
workers = agents[1:]
role_skills = ('orchestration', 'design-proposal', 'rubber-duck',
               'task-breakdown', 'code-review', 'security-review')

def split_frontmatter_body(text):
    if not text.startswith('---\n'):
        return None, None
    end = text.find('\n---', 4)
    if end == -1:
        return None, None
    return text[4:end], text[end + 5:]

def frontmatter(path):
    fm, _ = split_frontmatter_body(path.read_text())
    return fm

def scalar(fm, key):
    match = re.search(rf'(?m)^{re.escape(key)}:[ \t]*(.+?)[ \t]*$', fm)
    return match.group(1).strip().strip('"') if match else None

def model_tuple(fields):
    provider = fields.get('providerID') or fields.get('provider')
    model_id = fields.get('model') or fields.get('id')
    variant = fields.get('variant')
    if not provider or not model_id:
        return None
    return (provider, model_id, variant)

def parse_selector(value):
    value = value.strip().strip('"\'')
    variant = None
    if '#' in value:
        value, variant = value.rsplit('#', 1)
    if '/' not in value:
        return None
    provider, model_id = value.split('/', 1)
    if not provider or not model_id or (variant is not None and not variant):
        return None
    return (provider, model_id, variant)

def parse_flow_model(value):
    inner = value.strip()
    if not (inner.startswith('{') and inner.endswith('}')):
        return None
    fields = {}
    for part in inner[1:-1].split(','):
        if ':' not in part:
            return None
        key, val = part.split(':', 1)
        fields[key.strip().strip('"\'')] = val.strip().strip('"\'')
    return model_tuple(fields)

def parse_model(fm):
    match = re.search(r'(?m)^model:[ \t]*(.*?)[ \t]*$', fm)
    if match is None:
        return None
    value = match.group(1).strip()
    if value:
        if value.startswith('{'):
            return parse_flow_model(value)
        return parse_selector(value)
    fields = {}
    rest = fm[match.end():]
    for line in rest.splitlines():
        if not line.strip():
            continue
        if not re.match(r'^\s+', line):
            break
        field = re.match(
            r'^\s+(providerID|provider|model|id|variant):[ \t]*(.+?)[ \t]*$',
            line)
        if field:
            fields[field.group(1)] = field.group(2).strip().strip('"\'')
    return model_tuple(fields)

def permission_rules(fm):
    rules = []
    current = None
    in_permissions = False
    for line in fm.splitlines():
        if re.match(r'^permissions:\s*$', line):
            in_permissions = True
            continue
        if not in_permissions:
            continue
        if re.match(r'^\S', line):
            break
        match = re.match(r'^\s*-\s+action:\s*(.+?)\s*$', line)
        if match:
            current = {'action': match.group(1).strip().strip('"')}
            rules.append(current)
            continue
        match = re.match(r'^\s+(resource|effect):\s*(.+?)\s*$', line)
        if match and current is not None:
            current[match.group(1)] = match.group(2).strip().strip('"')
    return rules

def effective(rules, action, resource):
    result = 'allow'
    for rule in rules:
        if (fnmatch.fnmatchcase(action, rule.get('action', ''))
                and fnmatch.fnmatchcase(resource, rule.get('resource', ''))):
            result = rule.get('effect')
    return result

def has_rule(rules, action, resource, effect):
    return any(rule.get('action') == action
               and rule.get('resource') == resource
               and rule.get('effect') == effect for rule in rules)

def frontmatter_fields(fm):
    fields = {}
    current = None
    for line in fm.splitlines():
        match = re.match(r'^([A-Za-z0-9_-]+):(.*)$', line)
        if match:
            current = match.group(1)
            if current in fields:
                fields[current] += '\n' + line
            else:
                fields[current] = line
            continue
        if current is not None:
            fields[current] += '\n' + line
    return {key: value.rstrip() for key, value in fields.items()}

def compare_agent_pair(left_text, right_text, left_model, right_model):
    errs = []
    left_fm, left_body = split_frontmatter_body(left_text)
    right_fm, right_body = split_frontmatter_body(right_text)
    if left_fm is None or right_fm is None:
        return ['missing or malformed frontmatter']
    if left_body != right_body:
        errs.append('body after frontmatter differs')
    if permission_rules(left_fm) != permission_rules(right_fm):
        errs.append('ordered permissions differ')
    left_fields = frontmatter_fields(left_fm)
    right_fields = frontmatter_fields(right_fm)
    left_keys = set(left_fields) - {'model', 'description'}
    right_keys = set(right_fields) - {'model', 'description'}
    if left_keys != right_keys:
        errs.append(
            f'frontmatter keys differ: {sorted(left_keys)} vs {sorted(right_keys)}')
    for key in sorted(left_keys & right_keys):
        if left_fields[key] != right_fields[key]:
            errs.append(f'frontmatter {key} differs')
    if parse_model(left_fm) != parse_selector(left_model):
        errs.append(f'economical model must be {left_model}')
    if parse_model(right_fm) != parse_selector(right_model):
        errs.append(f'intelligent model must be {right_model}')
    left_desc = (scalar(left_fm, 'description') or '').lower()
    right_desc = (scalar(right_fm, 'description') or '').lower()
    if 'economical' not in left_desc or 'default' not in left_desc:
        errs.append('economical description must name the economical default tier')
    if ('intelligent' not in right_desc
            or 'high-complexity' not in right_desc
            or 'high-risk' not in right_desc):
        errs.append(
            'intelligent description must name high-complexity/high-risk escalation')
    return errs

selector_tier = 'opencode-go/deepseek-v4.1-flash#max'
expected_tier = ('opencode-go', 'deepseek-v4.1-flash', 'max')
check(parse_selector(selector_tier) == expected_tier,
      'model parser self-test: scalar selector with variant')
check(parse_model('model: ' + selector_tier + '\n') == expected_tier,
      'model parser self-test: scalar frontmatter form')
check(parse_model('model:\n  providerID: opencode-go\n  model: deepseek-v4.1-flash\n  variant: max\n')
      == expected_tier,
      'model parser self-test: expanded block mapping form')
check(parse_model('model: {providerID: opencode-go, model: deepseek-v4.1-flash, variant: max}\n')
      == expected_tier,
      'model parser self-test: expanded inline mapping form')
check(parse_model('model: opencode-go/glm-5.3-flash\n')
      == ('opencode-go', 'glm-5.3-flash', None),
      'model parser self-test: variantless selector')

frontmatters = {}
for name in agents:
    path = agents_dir / f'{name}.md'
    check(path.is_file(), f'agent {name} missing')
    if not path.is_file():
        continue
    fm = frontmatter(path)
    check(fm is not None, f'agent {name} missing frontmatter')
    if fm is None:
        continue
    frontmatters[name] = fm
    check(scalar(fm, 'mode') is not None, f'agent {name} missing mode')
    check(parse_model(fm) == parse_selector(agent_models[name]),
          f'agent {name} model must be {agent_models[name]}')
    expected_mode = 'primary' if name == 'orchestrator' else 'subagent'
    check(scalar(fm, 'mode') == expected_mode,
          f'agent {name} must be mode: {expected_mode}')

pair_specs = (
    ('design', 'design-intelligent'),
    ('implementer', 'implementer-intelligent'),
)
for economical, intelligent in pair_specs:
    economical_path = agents_dir / f'{economical}.md'
    intelligent_path = agents_dir / f'{intelligent}.md'
    for name, path in ((economical, economical_path),
                       (intelligent, intelligent_path)):
        check(path.is_file() and not path.is_symlink(),
              f'agent {name} must be a regular file')
    if not economical_path.is_file() or not intelligent_path.is_file():
        continue
    pair_errors = compare_agent_pair(
        economical_path.read_text(), intelligent_path.read_text(),
        agent_models[economical], agent_models[intelligent])
    for error in pair_errors:
        check(False, f'{economical}/{intelligent} parity: {error}')

fixture_left = (
    '---\n'
    'description: Economical worker (default tier)\n'
    'mode: subagent\n'
    'model: opencode-go/deepseek-v4.1-flash#max\n'
    'permissions:\n'
    '  - action: edit\n'
    '    resource: "*"\n'
    '    effect: deny\n'
    '  - action: shell\n'
    '    resource: "*"\n'
    '    effect: deny\n'
    '---\n'
    '\n# Worker\n\nBody.\n'
)
fixture_right = (
    fixture_left
    .replace('Economical worker (default tier)',
             'Intelligent worker for high-complexity or high-risk escalation')
    .replace('opencode-go/deepseek-v4.1-flash#max',
             'opencode-go/kimi-k3.2-flash#max')
)
econ_sel = 'opencode-go/deepseek-v4.1-flash#max'
intel_sel = 'opencode-go/kimi-k3.2-flash#max'
check(compare_agent_pair(fixture_left, fixture_right, econ_sel, intel_sel) == [],
      'pair parity self-test: valid synthetic pair is accepted')

def mutation_rejected(left, right, needle, label):
    mutation_errors = compare_agent_pair(left, right, econ_sel, intel_sel)
    check(any(needle in error for error in mutation_errors),
          f'pair parity self-test rejects {label} (got {mutation_errors})')

mutation_rejected(
    fixture_left,
    fixture_right.replace('Body.', 'Changed body.'),
    'body', 'changed body')
mutation_rejected(
    fixture_left,
    fixture_right.replace(
        '  - action: edit\n'
        '    resource: "*"\n'
        '    effect: deny\n'
        '  - action: shell\n'
        '    resource: "*"\n'
        '    effect: deny\n',
        '  - action: shell\n'
        '    resource: "*"\n'
        '    effect: deny\n'
        '  - action: edit\n'
        '    resource: "*"\n'
        '    effect: deny\n'),
    'permission', 'permission order')
mutation_rejected(
    fixture_left,
    fixture_right.replace(
        '  - action: edit\n'
        '    resource: "*"\n'
        '    effect: deny\n',
        '  - action: edit\n'
        '    resource: "*"\n'
        '    effect: allow\n'),
    'permission', 'permission effect')
mutation_rejected(
    fixture_left,
    fixture_right.replace('mode: subagent', 'mode: primary'),
    'mode', 'mode')
mutation_rejected(
    fixture_left,
    fixture_right.replace('opencode-go/kimi-k3.2-flash#max',
                          'opencode-go/other-flash#max'),
    'model', 'model')
mutation_rejected(
    fixture_left,
    fixture_right.replace('mode: subagent\n',
                          'mode: subagent\nhidden: true\n'),
    'key', 'extra frontmatter key')

orchestrator = frontmatters.get('orchestrator')
if orchestrator is not None:
    rules = permission_rules(orchestrator)
    check(has_rule(rules, 'edit', '*', 'deny'),
          'orchestrator must deny edit *')
    for resource in ('**/openspec/changes/**', '**/stores/*/ledger/**'):
        check(has_rule(rules, 'edit', resource, 'allow'),
              f'orchestrator must allow edit {resource}')
    edit_allows = sorted(rule.get('resource') for rule in rules
                         if rule.get('action') == 'edit'
                         and rule.get('effect') == 'allow')
    check(edit_allows == ['**/openspec/changes/**', '**/stores/*/ledger/**'],
          'orchestrator edit allow-list must be exactly '
          f'**/openspec/changes/** and **/stores/*/ledger/**, got {edit_allows}')
    check(not any('.superpowers' in (rule.get('resource') or '')
                  for rule in rules),
          'orchestrator must not allow or deny a .superpowers resource')
    check(not has_rule(rules, 'edit', '**/ledger/**', 'allow'),
          'orchestrator must not allow the broad **/ledger/** resource')
    for rule in rules:
        if rule.get('action') != 'edit':
            continue
        resource = rule.get('resource') or ''
        check(not os.path.isabs(resource) and not resource.startswith('/'),
              f'orchestrator edit resource must be relative: {resource}')

    # The store-ledger allow is expressed relative to the drafting store, where
    # store_path is stores/<id> and layout.ledger is ledger. Prove the rule the
    # agent file actually declares matches a real artifact path, without ever
    # printing the resolved root.
    ledger_rules = [rule.get('resource') for rule in rules
                    if rule.get('action') == 'edit'
                    and rule.get('effect') == 'allow'
                    and 'ledger' in (rule.get('resource') or '')]
    check(len(ledger_rules) == 1,
          'orchestrator must declare exactly one store-ledger edit allow')
    ledger_root = None
    try:
        probe = subprocess.run(['drafting', 'path', '--ledger'],
                               capture_output=True, text=True, timeout=10)
        if probe.returncode == 0 and probe.stdout.strip():
            ledger_root = probe.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        ledger_root = None
    if ledger_root is None:
        try:
            local = json.loads(
                (repo / '.devcontainer' / 'drafting.json').read_text())
            base = local.get('path')
            store_path = local.get('store_path')
            ledger = (local.get('layout') or {}).get('ledger')
            if base and store_path and ledger:
                ledger_root = str(pathlib.Path(base) / store_path / ledger)
        except (OSError, ValueError):
            ledger_root = None
    if ledger_root is None:
        print('SKIP: store-ledger glob check (no ledger root resolved)')
    elif ledger_rules:
        sample = f'{ledger_root}/2026-12-13-example-slug'
        check(fnmatch.fnmatch(sample, ledger_rules[0]),
              'orchestrator store-ledger allow must match a real artifact path')
    check(not has_rule(rules, 'edit', '**/openspec/**', 'allow'),
          'orchestrator must not allow edit on all of **/openspec/**')
    check(has_rule(rules, 'subagent', '*', 'deny'),
          'orchestrator must deny subagent *')
    check(effective(rules, 'subagent', 'unknown-agent') == 'deny',
          'orchestrator must deny an unknown subagent ID')
    for worker in workers:
        check(has_rule(rules, 'subagent', worker, 'allow'),
              f'orchestrator must allow subagent {worker}')
        check(effective(rules, 'subagent', worker) == 'allow',
              f'orchestrator must allow subagent {worker} effectively')
    check(has_rule(rules, 'question', '*', 'allow'),
          'orchestrator must allow question *')
    check(has_rule(rules, 'skill', '*', 'allow'),
          'orchestrator must allow skill *')

for name in read_only:
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    check(has_rule(rules, 'edit', '*', 'deny'),
          f'{name} must deny edit *')
    check(has_rule(rules, 'question', '*', 'deny'),
          f'{name} must deny question *')
    check(has_rule(rules, 'subagent', '*', 'deny'),
          f'{name} must deny subagent *')
    for action in ('execute', 'webfetch', 'websearch', 'external_directory',
                   'opencode_*', 'worktree_*', 'session_*',
                   'search-*'):
        check(has_rule(rules, action, '*', 'deny'),
              f'{name} must deny {action} *')

for name in ('orchestrator', 'copy-writer', 'design', 'design-intelligent',
             'rubber-duck', 'task-enumerator', 'implementer',
             'implementer-intelligent', 'validator', 'security-reviewer'):
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    check(has_rule(rules, 'search-*', '*', 'deny'),
          f'{name} must deny search-* *')

strict_read_only = {'design': 'design-proposal',
                    'design-intelligent': 'design-proposal',
                    'rubber-duck': 'rubber-duck',
                    'task-enumerator': 'task-breakdown'}
for name, skill in strict_read_only.items():
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    check(has_rule(rules, 'shell', '*', 'deny'),
          f'{name} must deny shell *')
    check(has_rule(rules, 'skill', skill, 'allow'),
          f'{name} must allow its role skill {skill}')

for name in ('validator', 'security-reviewer'):
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    check(has_rule(rules, 'shell', '*', 'allow'),
          f'{name} must allow shell for tests and git')
    for resource in ('git push*', 'git reset --hard*', 'rm -rf*'):
        check(has_rule(rules, 'shell', resource, 'deny'),
              f'{name} must deny shell {resource}')

readonly_matrix = [
    ('edit', 'README.md', 'deny'),
    ('shell', 'echo hi', 'deny'),
    ('execute', 'python3', 'deny'),
    ('webfetch', 'https://example.invalid', 'deny'),
    ('websearch', 'query', 'deny'),
    ('question', 'user', 'deny'),
    ('subagent', 'implementer', 'deny'),
    ('skill', 'design-proposal', 'allow'),
    ('skill', 'test-driven-development', 'deny'),
    ('search-parallel_web_search', '*', 'deny'),
]
for name in ('design', 'design-intelligent'):
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    for action, resource, expected in readonly_matrix:
        actual = effective(rules, action, resource)
        check(actual == expected,
              f'{name} permission matrix: {action} {resource} '
              f'expected {expected}, got {actual}')

implementer_matrix = [
    ('edit', 'src/app.py', 'allow'),
    ('shell', 'git status', 'allow'),
    ('shell', 'git push origin main', 'deny'),
    ('shell', 'git reset --hard HEAD', 'deny'),
    ('question', 'user', 'deny'),
    ('subagent', 'design', 'deny'),
    ('search-parallel_web_search', '*', 'deny'),
    ('skill', 'test-driven-development', 'allow'),
    ('skill', 'systematic-debugging', 'allow'),
    ('skill', 'verification-before-completion', 'allow'),
    ('skill', 'receiving-code-review', 'allow'),
    ('skill', 'design-proposal', 'deny'),
]
for name in ('implementer', 'implementer-intelligent'):
    fm = frontmatters.get(name)
    if fm is None:
        continue
    rules = permission_rules(fm)
    check(has_rule(rules, 'edit', '*', 'allow'),
          f'{name} must allow edit *')
    check(has_rule(rules, 'question', '*', 'deny'),
          f'{name} must deny question *')
    check(has_rule(rules, 'subagent', '*', 'deny'),
          f'{name} must deny subagent *')
    check(has_rule(rules, 'shell', '*', 'allow'),
          f'{name} must allow shell *')
    check(has_rule(rules, 'shell', 'git push*', 'deny'),
          f'{name} must deny git push')
    check(has_rule(rules, 'shell', 'git reset --hard*', 'deny'),
          f'{name} must deny git reset --hard')
    for skill in ('test-driven-development', 'systematic-debugging',
                  'verification-before-completion', 'receiving-code-review'):
        check(has_rule(rules, 'skill', skill, 'allow'),
              f'{name} must allow skill {skill}')
    for action, resource, expected in implementer_matrix:
        actual = effective(rules, action, resource)
        check(actual == expected,
              f'{name} permission matrix: {action} {resource} '
              f'expected {expected}, got {actual}')

research = frontmatters.get('research')
if research is not None:
    rules = permission_rules(research)
    for action, resource, effect, label in (
            ('edit', '*', 'deny', 'edit *'),
            ('edit', 'research/**', 'allow', 'edit research/**'),
            ('shell', '*', 'deny', 'shell *'),
            ('websearch', '*', 'deny', 'websearch *'),
            ('execute', '*', 'deny', 'execute *'),
            ('subagent', '*', 'deny', 'subagent *'),
            ('question', '*', 'deny', 'question *'),
            ('search-*', '*', 'allow', 'search MCP tools')):
        check(has_rule(rules, action, resource, effect),
              f'research must keep {label}')

copy_writer = frontmatters.get('copy-writer')
if copy_writer is not None:
    rules = permission_rules(copy_writer)
    for action, resource, effect, label in (
            ('edit', '*', 'deny', 'edit *'),
            ('edit', '.opencode/**', 'deny', 'edit .opencode/**'),
            ('search-*', '*', 'deny', 'search MCP deny'),
            ('subagent', '*', 'deny', 'subagent *'),
            ('question', '*', 'deny', 'question *')):
        check(has_rule(rules, action, resource, effect),
              f'copy-writer must keep {label}')

found_skills = {path.parent.name: path
                for path in skills_dir.rglob('SKILL.md')}
for skill in role_skills:
    check(skill in found_skills, f'role skill {skill} missing SKILL.md')
check('run-research' in found_skills, 'run-research skill missing')
for skill in ('technical-writing', 'writing-design-docs', 'recording-decisions',
              'writing-changelogs', 'writing-runbooks', 'writing-issues',
              'writing-postmortems', 'documenting-legacy-codebases',
              'diagramming-processes', 'documenting-contracts',
              'reviewing-technical-prose', 'writing-clearly-and-concisely',
              'writing-commits-and-pull-requests', 'writing-readmes'):
    check(skill in found_skills, f'writing skill {skill} missing')

agents_doc = ' '.join((repo / '.opencode' / 'AGENTS.md').read_text().split())
tiered_agents_markers = (
    '`design` and `implementer` use `opencode-go/deepseek-v4.1-flash#max`',
    '`design-intelligent` and `implementer-intelligent` use '
    '`opencode-go/kimi-k3.2-flash#max`',
    '`orchestrator` uses `opencode-go/glm-5.3-flash`',
    'The other six subagents and the top-level default',
    '`opencode-go/deepseek-v4.1-flash`',
    'editing the agent file, `.opencode/AGENTS.md`, `README.md`, '
    '`docs/configuration.md`, and the matching static expectation in '
    '`test/devcontainer-smoke.sh` in the same change',
)
for marker in tiered_agents_markers:
    check(marker in agents_doc,
          f'AGENTS.md must document the tiered model roster marker {marker!r}')

def heading_section(text, title):
    match = re.search(r'(?m)^(#{2,4}) ' + re.escape(title) + r'$', text)
    if match is None:
        return None
    level = len(match.group(1))
    rest = text[match.end():]
    following = re.search(r'(?m)^#{1,%d} ' % level, rest)
    return rest[:following.start()] if following else rest

readme_path = repo / 'README.md'
readme_text = readme_path.read_text() if readme_path.is_file() else ''
control_section = heading_section(
    readme_text, 'Control plane and agent workflow')
check(control_section is not None,
      'README.md missing the Control plane and agent workflow section')
if control_section is not None:
    for role in ('orchestrator', 'research', 'copy-writer', 'design',
                 'design-intelligent', 'rubber-duck', 'task-enumerator',
                 'implementer', 'implementer-intelligent', 'validator',
                 'security-reviewer'):
        check(role in control_section,
              f'README.md control plane section must name {role}')
for phrase in ('other eight agents', 'Nine agent definitions',
               'eight subagents'):
    check(phrase not in readme_text,
          f'README.md must not contain the old count phrase {phrase!r}')

security_skill_path = skills_dir / 'security-review' / 'SKILL.md'
if security_skill_path.is_file():
    security_text = security_skill_path.read_text()
    non_research_parenthetical = re.search(
        r'every non-research agent \(([^)]*)\)', security_text)
    check(non_research_parenthetical is not None,
          'security-review skill must list every non-research control-plane agent in parentheses')
    if non_research_parenthetical:
        listed_non_research = set(re.findall(
            r'`([^`]+)`', non_research_parenthetical.group(1)))
        expected_non_research = {
            'orchestrator', 'copy-writer', 'design', 'design-intelligent',
            'rubber-duck', 'task-enumerator', 'implementer',
            'implementer-intelligent', 'validator', 'security-reviewer',
        }
        check(listed_non_research == expected_non_research,
              'security-review skill must list exactly the ten non-research '
              f'control-plane agents, got {sorted(listed_non_research)}')

if errors:
    for error in errors:
        print(f'FAIL: {error}')
    sys.exit(1)
print('PASS: agent roster')
PY
  bash -n "$REPO/.devcontainer/post-create.sh"
  echo 'PASS: post-create.sh syntax'
  bash -n "$REPO/.devcontainer/host-init.sh"
  echo 'PASS: host-init.sh syntax'
  bash -n "$REPO/.devcontainer/bin/gh-app"
  python3 -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text())' \
    "$REPO/.devcontainer/bin/gh-app-token"
  echo 'PASS: GitHub App helper syntax'
  bash -n "$REPO/.devcontainer/bin/repo"
  echo 'PASS: repo helper syntax'
  bash -n "$REPO/.devcontainer/bin/beads"
  echo 'PASS: beads helper syntax'
  bash -n "$REPO/scripts/render-excalidraw.sh"
  echo 'PASS: Excalidraw renderer syntax'
  say "T1d Agents smoke"
  bash "$SCRIPT_DIR/agents-smoke.sh"
  say "T1e Skills smoke"
  bash "$SCRIPT_DIR/skills-smoke.sh"
  say "T1f OpenSpec smoke"
  bash "$SCRIPT_DIR/openspec-smoke.sh"
  say "T1g OpenSpec workflow smoke"
  bash "$SCRIPT_DIR/openspec-workflow-smoke.sh"
  say "T1h Docs smoke"
  bash "$SCRIPT_DIR/docs-smoke.sh"
  say "T1i Git safe.directory"
  bash "$SCRIPT_DIR/git-safe-directory-test.sh"
  say "T1j host-init"
  bash -n "$SCRIPT_DIR/host-init-test.sh"
  if [ ! -x "$SCRIPT_DIR/host-init-test.sh" ]; then
    die "host-init-test.sh must be executable"
  fi
  bash "$SCRIPT_DIR/host-init-test.sh"
}

run_app_token() {
  say "T1b GitHub App token tests"
  python3 "$SCRIPT_DIR/github-app-token-test.py" -v
}

run_build() {
  prepare_copy
  say "T2 image/feature build"
  if ! devcontainer build --workspace-folder "$COPY" --frozen-lockfile \
      >"$COPY/build.stdout" 2>"$COPY/build.stderr"; then
    tail -80 "$COPY/build.stderr" >&2 || true
    tail -80 "$COPY/build.stdout" >&2 || true
    die "devcontainer build failed"
  fi
  echo 'PASS: image/feature build'
}

run_pre_smoke() {
  local cid
  cid="$(container_id)"
  say "T3 pre-post-create smoke"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$n"; else bad "$n"; fi; }
check_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then pass "$n"; else bad "$n (expected '$e', got '$a')"; fi; }

check_eq "identity: user" developer "$(id -un)"
check_eq "identity: shell" /bin/bash "$(getent passwd developer | cut -d: -f7)"
check "identity: passwordless sudo" sudo -n true
check_eq "home" /home/developer "$HOME"

check_eq "git system safe.directory" /workspace \
  "$(git config --system --get-all safe.directory)"
check "git system safe.directory: no wildcard" bash -c \
  '! git config --system --get-all safe.directory | grep -qF "*"'

for c in git curl yq glow bd opencode go node npm python3 uv bun fzf kind kubectx kubens kubectl helm gh docker ssh rg less nvim starship unzip zip; do
  check "command: $c" command -v "$c"
done

arg() { sed -n "s/^ARG $1=//p" /workspace/.devcontainer/Dockerfile | head -1 | tr -d '"'; }
glow_expected="$(arg GLOW_VERSION)"
kubectl_expected="$(arg KUBECTL_VERSION)"
helm_expected="$(arg HELM_VERSION)"
bd_expected="$(arg BD_VERSION)"
opencode_expected="$(arg OPENCODE_VERSION)"
check "dockerfile: GLOW_VERSION" test -n "$glow_expected"
check "dockerfile: KUBECTL_VERSION" test -n "$kubectl_expected"
check "dockerfile: HELM_VERSION" test -n "$helm_expected"
check "dockerfile: BD_VERSION" test -n "$bd_expected"
check "dockerfile: OPENCODE_VERSION" test -n "$opencode_expected"
check_eq "kubectl version" "$kubectl_expected" \
  "$(kubectl version --client -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["clientVersion"]["gitVersion"])')"
check_eq "helm version" "$helm_expected" \
  "$(helm version --template '{{.Version}}')"
check_eq "opencode version" "$opencode_expected" "$(opencode --version | sed -e 's/^opencode //' -e 's/^v//')"
check "run: bd" bd version
check "run: bd version" bash -c "bd version | grep -qF '${bd_expected#v}'"
check "run: sudo bd version" sudo -n bd version
check "minikube absent" bash -c '! command -v minikube'
check "package: bash-completion" dpkg -s bash-completion
check "package: less" dpkg -s less

check "run: node" node --version
check "run: npm" npm --version
check "run: python3" python3 --version
check "run: go" go version
check "run: uv" uv --version
check "run: bun" bun --version
check "run: yq" yq --version
check "run: glow" glow --version
check "run: glow version" bash -c "glow --version | grep -qF '${glow_expected#v}'"
check "run: glow pager" bash -c 'printf "# pager\n" >/tmp/glow-pager.md && env -u PAGER glow /tmp/glow-pager.md --pager </dev/null >/dev/null && rm -f /tmp/glow-pager.md'
check "run: opencode" opencode --version
check "run: nvim" nvim --version
check "run: starship" starship --version
check "specify absent" bash -c '! command -v specify'
check "run: unzip" unzip -v
check "run: zip" zip -v

docker_ok=0
for _ in $(seq 1 60); do
  if docker info >/dev/null 2>&1; then docker_ok=1; break; fi
  sleep 2
done
check_eq "dind: docker info" 1 "$docker_ok"
check "dind: docker compose" docker compose version
check "dind: docker buildx" docker buildx version

for d in "$HOME/.local/share/opencode" "$HOME/.local/state/opencode" \
         "$HOME/.local/share/opentui" "$HOME/.local/share/uv" \
         "$HOME/.local/state/nvim" "$HOME/.local/share/nvim" "$HOME/.kube"; do
  if [ -d "$d" ]; then
    check_eq "owner: $d" developer "$(stat -c '%U' "$d")"
  else
    bad "missing dir: $d"
  fi
done
if [ -L /worktrees ]; then
  check_eq "/worktrees symlink" /workspace/repos "$(readlink /worktrees)"
else
  bad "/worktrees must be a symlink to /workspace/repos"
fi
check "locale: en_US.utf8" bash -c "locale -a | grep -qi en_US"

tz_arg="$(arg TZ)"
container_tz="$(yq -r '.containerEnv.TZ // ""' /workspace/.devcontainer/devcontainer.json)"
tz_template='${localEnv:DEVCONTAINER_TZ:America/Los_Angeles}'
check "dockerfile: TZ" test -n "$tz_arg"
if [ "$container_tz" = "$tz_template" ]; then
  check "env: TZ" test -n "${TZ:-}"
elif [ -n "$container_tz" ]; then
  check_eq "env: TZ" "$container_tz" "${TZ:-}"
else
  check_eq "env: TZ" "$tz_arg" "${TZ:-}"
fi
check "timezone: zoneinfo present" test -f "/usr/share/zoneinfo/$tz_arg"
check "timezone: localtime matches image default" \
  cmp -s /etc/localtime "/usr/share/zoneinfo/$tz_arg"
check_eq "timezone: /etc/timezone" "$tz_arg" "$(cat /etc/timezone 2>/dev/null || true)"

tz_summer_ref="$(TZ="$tz_arg" date -d '2026-07-01 12:00:00 UTC' +%z)"
tz_winter_ref="$(TZ="$tz_arg" date -d '2026-01-15 12:00:00 UTC' +%z)"
check_eq "timezone: summer offset" "$tz_summer_ref" \
  "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
check_eq "timezone: winter offset" "$tz_winter_ref" \
  "$(env -u TZ date -d '2026-01-15 12:00:00 UTC' +%z)"
check_eq "timezone: summer abbreviation" \
  "$(TZ="$tz_arg" date -d '2026-07-01 12:00:00 UTC' +%Z)" \
  "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%Z)"
check_eq "timezone: clean env offset" "$tz_summer_ref" \
  "$(env -i PATH=/usr/bin:/bin date -d '2026-07-01 12:00:00 UTC' +%z)"
check_eq "timezone: sudo clean env offset" "$tz_summer_ref" \
  "$(sudo -n env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
check_eq "clock: UTC rendering" +0000 "$(date -u +%z)"

if [ "$fail" -ne 0 ]; then echo "PRE-SMOKE FAILED"; exit 1; fi
echo "PRE-SMOKE PASSED"
EOS
}

run_smoke() {
  local cid
  cid="$(container_id)"
  say "T4 runtime smoke"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$n"; else bad "$n"; fi; }
check_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then pass "$n"; else bad "$n (expected '$e', got '$a')"; fi; }

check_eq "identity: user" developer "$(id -un)"
check_eq "identity: shell" /bin/bash "$(getent passwd developer | cut -d: -f7)"
check "identity: passwordless sudo" sudo -n true
check_eq "home" /home/developer "$HOME"
check_eq "env: LANG" en_US.UTF-8 "${LANG:-}"
check_eq "env: LC_ALL" en_US.UTF-8 "${LC_ALL:-}"
check_eq "env: STARSHIP_CONFIG" /workspace/.devcontainer/starship.toml "${STARSHIP_CONFIG:-}"
check_eq "env: EDITOR" nvim "${EDITOR:-}"
check_eq "env: KUBECONFIG" /home/developer/.kube/config "${KUBECONFIG:-}"

for c in git curl yq glow bd opencode go node npm python3 uv bun fzf kind kubectx kubens kubectl helm gh docker ssh rg less nvim starship unzip zip gh-app-token gh-app drafting beads; do
  check "command: $c" command -v "$c"
done
check "run: gh-app-token help" gh-app-token --help
check "run: drafting help" drafting --help
check "run: beads help" beads --help
check "run: gh-app-token missing config" bash -c \
  'out=$(env -u GITHUB_APP_CLIENT_ID -u GITHUB_APP_ID -u GITHUB_APP_INSTALLATION_ID \
       -u GITHUB_APP_PRIVATE_KEY_FILE -u GITHUB_API_URL -u GITHUB_SERVER_URL \
       gh-app-token --env-file /dev/null token 2>&1); rc=$?; \
       test "$rc" -eq 2 && printf "%s" "$out" | grep -q GITHUB_APP_CLIENT_ID'

arg() { sed -n "s/^ARG $1=//p" /workspace/.devcontainer/Dockerfile | head -1 | tr -d '"'; }
glow_expected="$(arg GLOW_VERSION)"
kubectl_expected="$(arg KUBECTL_VERSION)"
helm_expected="$(arg HELM_VERSION)"
bd_expected="$(arg BD_VERSION)"
check "dockerfile: GLOW_VERSION" test -n "$glow_expected"
check "dockerfile: KUBECTL_VERSION" test -n "$kubectl_expected"
check "dockerfile: HELM_VERSION" test -n "$helm_expected"
check "dockerfile: BD_VERSION" test -n "$bd_expected"
check_eq "kubectl version" "$kubectl_expected" \
  "$(kubectl version --client -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["clientVersion"]["gitVersion"])')"
check_eq "helm version" "$helm_expected" \
  "$(helm version --template '{{.Version}}')"
check "run: bd version" bash -c "bd version | grep -qF '${bd_expected#v}'"
check "minikube absent" bash -c '! command -v minikube'

tz_expected="${TZ:-}"
check "env: TZ" test -n "$tz_expected"
if [ -n "$tz_expected" ]; then
  check "timezone: zoneinfo present" test -f "/usr/share/zoneinfo/$tz_expected"
  check "timezone: localtime matches TZ" \
    cmp -s /etc/localtime "/usr/share/zoneinfo/$tz_expected"
  check_eq "timezone: /etc/timezone" "$tz_expected" \
    "$(cat /etc/timezone 2>/dev/null || true)"

  tz_summer_ref="$(TZ="$tz_expected" date -d '2026-07-01 12:00:00 UTC' +%z)"
  tz_winter_ref="$(TZ="$tz_expected" date -d '2026-01-15 12:00:00 UTC' +%z)"
  check_eq "timezone: summer offset" "$tz_summer_ref" \
    "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
  check_eq "timezone: winter offset" "$tz_winter_ref" \
    "$(env -u TZ date -d '2026-01-15 12:00:00 UTC' +%z)"
  check_eq "timezone: summer abbreviation" \
    "$(TZ="$tz_expected" date -d '2026-07-01 12:00:00 UTC' +%Z)" \
    "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%Z)"
  check_eq "timezone: clean env offset" "$tz_summer_ref" \
    "$(env -i PATH=/usr/bin:/bin date -d '2026-07-01 12:00:00 UTC' +%z)"
  check_eq "timezone: sudo clean env offset" "$tz_summer_ref" \
    "$(sudo -n env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
fi
check_eq "clock: UTC rendering" +0000 "$(date -u +%z)"

check "run: node" node --version
check "run: npm" npm --version
check "run: go" go version
check "run: python3" python3 --version
check "run: uv" uv --version
check "run: bun" bun --version
check "run: fzf" fzf --version
check "run: kind" kind --version
check "run: kubectl" kubectl version --client
check "run: helm" helm version --short
check "kubeconfig: writable" bash -c 'test -w "$HOME/.kube/config"'
check "kubeconfig: client-go lock" bash -c 'kubectl config set-context smoke-test --cluster=smoke --user=smoke >/dev/null && kubectl config delete-context smoke-test >/dev/null'
check "run: gh" gh --version
check "run: ssh" ssh -V
check "run: rg" rg --version
check "run: less" less --version
check "run: nvim" nvim --version
check "run: nvim headless" nvim --headless +q
check "run: starship" starship --version
check "run: starship prompt" starship prompt
check "specify absent" bash -c '! command -v specify'
check "run: unzip" unzip -v
check "run: zip" zip -v
check "archive round-trip" bash -c 'cd /tmp && rm -rf dc-zip-test && mkdir dc-zip-test && echo hello > dc-zip-test/hello.txt && zip -q -r dc-zip-test.zip dc-zip-test && rm -rf dc-zip-test && unzip -q dc-zip-test.zip && test "$(cat dc-zip-test/hello.txt)" = hello && rm -rf dc-zip-test dc-zip-test.zip'
yq_expected="$(sed -n 's/^ARG YQ_VERSION=//p' /workspace/.devcontainer/Dockerfile | head -1 | tr -d '"')"
check "run: yq version" bash -c "yq --version | grep -qF '$yq_expected'"
check "run: glow" glow --version
check "run: glow version" bash -c "glow --version | grep -qF '${glow_expected#v}'"
check "run: glow pager" bash -c 'printf "# pager\n" >/tmp/glow-pager.md && env -u PAGER glow /tmp/glow-pager.md --pager </dev/null >/dev/null && rm -f /tmp/glow-pager.md'
check "run: opencode" opencode --version
agents_file="$(mktemp)" || { printf 'FAIL: cannot create agents temp file\n' >&2; exit 1; }
agents_err="$(mktemp)" || { printf 'FAIL: cannot create agents error file\n' >&2; exit 1; }
if ! opencode --standalone debug agents >"$agents_file" 2>"$agents_err"; then
  bad "control-plane agents: debug agents failed"
  sed -n '1,40p' "$agents_err" >&2 || true
elif ! python3 - "$agents_file" <<'PY'
import json, sys
agents = {a['id']: a for a in json.load(open(sys.argv[1]))}
expected = {'orchestrator', 'research', 'copy-writer', 'design',
            'design-intelligent', 'rubber-duck', 'task-enumerator',
            'implementer', 'implementer-intelligent', 'validator',
            'security-reviewer'}
missing = expected - agents.keys()
assert not missing, f'missing agents: {sorted(missing)}'
assert agents['orchestrator']['mode'] == 'primary'
for name in expected - {'orchestrator'}:
    assert agents[name]['mode'] == 'subagent', name
runtime_models = {
    'orchestrator': 'glm-5.3-flash',
    'research': 'deepseek-v4.1-flash',
    'copy-writer': 'deepseek-v4.1-flash',
    'design': 'deepseek-v4.1-flash',
    'design-intelligent': 'kimi-k3.2-flash',
    'rubber-duck': 'deepseek-v4.1-flash',
    'task-enumerator': 'deepseek-v4.1-flash',
    'implementer': 'deepseek-v4.1-flash',
    'implementer-intelligent': 'kimi-k3.2-flash',
    'validator': 'deepseek-v4.1-flash',
    'security-reviewer': 'deepseek-v4.1-flash',
}
tier_agents = {'design', 'design-intelligent', 'implementer',
               'implementer-intelligent'}
for name in expected:
    resolved = agents[name]['model']
    assert resolved.get('providerID') == 'opencode-go', name
    # OpenCode 2.3.0 reports the model id under 'id'; older shapes used 'model'.
    assert resolved.get('id', resolved.get('model')) == runtime_models[name], name
    if name in tier_agents:
        assert resolved.get('variant') == 'max', (name, resolved)
print('PASS: control-plane agents')
PY
then
  bad "control-plane agents"
fi
hermetic=0
if [ -f /workspace/.dc-smoke-prefix ]; then
  hermetic=1
fi
if [ "$hermetic" -eq 1 ]; then
  if [ -f "$agents_file" ]; then
    if python3 - "$agents_file" <<'PY'
import json, sys
agents = {a['id']: a for a in json.load(open(sys.argv[1]))}
research = agents.get('research', {})
description = research.get('description', '')
assert description == 'Host test research override', description
system = research.get('system', '')
assert 'Host test research override body' in system, system[:200]
model = research.get('model', {})
assert model.get('providerID') == 'opencode-go', model
assert model.get('id', model.get('model')) == 'deepseek-v4.1-flash', model
permissions = research.get('permissions', [])
def matching(action, resource, effect):
    return [i for i, rule in enumerate(permissions)
            if rule.get('action') == action
            and rule.get('resource') == resource
            and rule.get('effect') == effect]
base = matching('edit', 'research/**', 'allow')
question = matching('question', '*', 'deny')
host = matching('edit', 'research/host/**', 'allow')
assert base, permissions
assert question, permissions
assert host, permissions
assert base[0] < host[0], (base, host)
PY
    then
      pass "host overlay: research agent override"
      pass "host overlay: research body and model"
      pass "host overlay: research permissions inherit and append"
    else
      bad "host overlay: research agent override"
      bad "host overlay: research body and model"
      bad "host overlay: research permissions inherit and append"
    fi
  fi
  # The first `opencode mcp list` can start the background service and read an
  # empty list before it has loaded the host overlay. Retry before failing.
  mcp_listed=0
  for _ in $(seq 1 15); do
    if opencode mcp list >"$HOME/.mcp-list.txt" 2>&1 \
        && grep -qF 'search-probe' "$HOME/.mcp-list.txt"; then
      mcp_listed=1
      break
    fi
    sleep 1
  done
  if [ "$mcp_listed" -eq 1 ]; then
    check "host overlay: search-probe listed" grep -qF 'search-probe' "$HOME/.mcp-list.txt"
    if [ -f /etc/opencode/opencode.json ]; then
      for server in search-parallel search-brave; do
        if grep -qF "\"$server\"" /etc/opencode/opencode.json; then
          check "host overlay: $server listed" grep -qF "$server" "$HOME/.mcp-list.txt"
        fi
      done
    fi
  else
    check "host overlay: search-probe listed" grep -qF 'search-probe' "$HOME/.mcp-list.txt"
    sed -n '1,40p' "$HOME/.mcp-list.txt" >&2 || true
  fi
  check "host overlay: project-probe denied" bash -c \
    '! grep -qF "project-probe" "$HOME/.mcp-list.txt"'
  check "host overlay: project plugin denied" test ! -e /tmp/project-plugin-ran
  check "host overlay: project plugin module denied" test ! -e /tmp/project-plugin-loaded
  test_root="$(mktemp -d)"
  if [ -d /workspace/test-remote.git ]; then
    if REPO_ROOT="$test_root" repo clone "file:///workspace/test-remote.git" >"$test_root/clone.log" 2>&1; then
      pass "repo clone: local remote"
    else
      bad "repo clone: local remote"
      sed -n '1,40p' "$test_root/clone.log" >&2 || true
    fi
    clone_dir="$test_root/local/test-remote"
    check "repo clone: checkout exists" test -d "$clone_dir"
    if [ -d "$clone_dir" ]; then
      if ( cd "$clone_dir" && opencode --standalone debug agents ) \
          >"$test_root/clone-agents.json" 2>"$test_root/clone-agents.err"; then
        pass "clone inheritance: debug agents"
      else
        bad "clone inheritance: debug agents"
        sed -n '1,40p' "$test_root/clone-agents.err" >&2 || true
      fi
      if [ -f "$test_root/clone-agents.json" ] \
          && python3 - "$test_root/clone-agents.json" <<'PY'
import json, sys
agents = {a['id']: a for a in json.load(open(sys.argv[1]))}
expected = {'orchestrator', 'research', 'copy-writer', 'design',
            'design-intelligent', 'rubber-duck', 'task-enumerator',
            'implementer', 'implementer-intelligent', 'validator',
            'security-reviewer'}
missing = expected - agents.keys()
assert not missing, f'missing agents: {sorted(missing)}'
assert agents['orchestrator']['mode'] == 'primary'
for name in expected - {'orchestrator'}:
    assert agents[name]['mode'] == 'subagent', name
runtime_models = {
    'orchestrator': 'glm-5.3-flash',
    'research': 'deepseek-v4.1-flash',
    'copy-writer': 'deepseek-v4.1-flash',
    'design': 'deepseek-v4.1-flash',
    'design-intelligent': 'kimi-k3.2-flash',
    'rubber-duck': 'deepseek-v4.1-flash',
    'task-enumerator': 'deepseek-v4.1-flash',
    'implementer': 'deepseek-v4.1-flash',
    'implementer-intelligent': 'kimi-k3.2-flash',
    'validator': 'deepseek-v4.1-flash',
    'security-reviewer': 'deepseek-v4.1-flash',
}
tier_agents = {'design', 'design-intelligent', 'implementer',
               'implementer-intelligent'}
for name in expected:
    model = agents[name]['model']
    assert model.get('providerID') == 'opencode-go', name
    assert model.get('id', model.get('model')) == runtime_models[name], name
    if name in tier_agents:
        assert model.get('variant') == 'max', (name, model)
PY
      then
        pass "clone inheritance: agents, modes, and models"
      else
        bad "clone inheritance: agents, modes, and models"
      fi
      for link in agents/orchestrator.md agents/research.md agents/design-intelligent.md agents/implementer-intelligent.md skills/orchestration; do
        check "clone inheritance: global link $link" test -L "$HOME/.config/opencode/$link"
      done
      if ( cd "$clone_dir" && REPO_ROOT="$test_root" repo worktree smoke-wt smoke-branch ) >"$test_root/worktree.log" 2>&1; then
        pass "repo worktree: created"
      else
        bad "repo worktree: created"
        sed -n '1,40p' "$test_root/worktree.log" >&2 || true
      fi
      worktree_dir="$test_root/.worktrees/local/test-remote/smoke-wt"
      check "repo worktree: path exists" test -d "$worktree_dir"
      if [ -d "$worktree_dir" ]; then
        git -C "$clone_dir" worktree remove --force "$worktree_dir" >/dev/null 2>&1 || rm -rf "$worktree_dir"
      fi
      if ( cd "$clone_dir" && REPO_ROOT="$test_root" repo worktree ../escape smoke-branch ) \
          >"$test_root/worktree-escape.log" 2>&1; then
        bad "repo worktree: rejects traversal"
      else
        pass "repo worktree: rejects traversal"
        check "repo worktree: traversal message" grep -qF 'invalid worktree name' "$test_root/worktree-escape.log"
      fi
      check "repo worktree: traversal creates nothing" test ! -e "$test_root/.worktrees/local/escape"
      check "repo worktree: traversal creates no sibling" test ! -e "$test_root/escape"
      if ( cd "$clone_dir" && REPO_ROOT="$test_root" repo fork upstream/repo .. ) \
          >"$test_root/fork-escape.log" 2>&1; then
        bad "repo fork: rejects traversal"
      else
        pass "repo fork: rejects traversal"
        check "repo fork: traversal message" grep -qF 'invalid fork owner' "$test_root/fork-escape.log"
      fi
      check "repo fork: traversal creates nothing" test ! -e "$test_root/repo"
      check "repo fork: traversal creates no parent sibling" test ! -e "$test_root/../repo"
      if ( cd "$test_root" && REPO_ROOT="$test_root" repo clone ../repo ) \
          >"$test_root/clone-escape.log" 2>&1; then
        bad "repo clone: rejects traversal"
      else
        pass "repo clone: rejects traversal"
        check "repo clone: traversal message" grep -qF "clone source must not contain" "$test_root/clone-escape.log"
      fi
      check "repo clone: traversal creates nothing" test ! -e "$test_root/local/repo"
      if ( cd "$clone_dir" && REPO_ROOT="$test_root" repo pr --detach ) \
          >"$test_root/pr-option.log" 2>&1; then
        bad "repo pr: rejects option injection"
      else
        pass "repo pr: rejects option injection"
        check "repo pr: injection message" grep -qF 'invalid pull request number' "$test_root/pr-option.log"
      fi
    fi
    rm -rf "$test_root"
  fi
fi
check "host overlay: /etc/opencode read-only" bash -c \
  'findmnt -no OPTIONS /etc/opencode 2>/dev/null | tr "," "\n" | grep -qx ro'

docker_ok=0
for _ in $(seq 1 60); do
  if docker info >/dev/null 2>&1; then docker_ok=1; break; fi
  sleep 2
done
check_eq "dind: docker info" 1 "$docker_ok"
check "dind: docker compose" docker compose version
check "dind: docker buildx" docker buildx version

for d in "$HOME/.local/share/opencode" "$HOME/.local/state/opencode" \
         "$HOME/.local/share/opentui" "$HOME/.local/share/uv" \
         "$HOME/.local/state/nvim" "$HOME/.local/share/nvim" "$HOME/.kube"; do
  if [ -d "$d" ]; then
    check_eq "owner: $d" developer "$(stat -c '%U' "$d")"
  else
    bad "missing dir: $d"
  fi
done
if [ -d /workspace/repos ]; then
  check_eq "owner: /workspace/repos" developer "$(stat -c '%U' /workspace/repos)"
  if touch /workspace/repos/.smoke-$$ 2>/dev/null; then rm -f /workspace/repos/.smoke-$$; pass "/workspace/repos writable"; else bad "/workspace/repos not writable"; fi
else
  bad "missing /workspace/repos"
fi
if [ -L /worktrees ]; then
  check_eq "/worktrees symlink" /workspace/repos "$(readlink /worktrees)"
else
  bad "/worktrees must be a symlink to /workspace/repos"
fi

check "bashrc: kubectl aliases" grep -q '# --- kubectl aliases ---' "$HOME/.bashrc"
check "bashrc: devcontainer aliases" grep -q '# --- devcontainer aliases ---' "$HOME/.bashrc"
check "bashrc: terminal paste" grep -q '# --- terminal paste ---' "$HOME/.bashrc"
check "bashrc: starship prompt" grep -q '# --- starship prompt ---' "$HOME/.bashrc"
check "bashrc: helm completion" grep -q '# --- helm completion ---' "$HOME/.bashrc"
check "bash-completion: _init_completion" bash -ic 'declare -F _init_completion'
check "completion: kubectl" bash -ic 'complete -p kubectl | grep -q __start_kubectl'
check "completion: helm" bash -ic 'complete -p helm | grep -q __start_helm'
check "alias: ll" bash -ic 'type ll >/dev/null 2>&1'
check "alias: vi" bash -ic 'type vi >/dev/null 2>&1'
check "alias: gs" bash -ic 'type gs >/dev/null 2>&1'
check "bashrc: github env" grep -q '# --- github env ---' "$HOME/.bashrc"
check "bashrc: no legacy brave env" bash -c '! grep -q "# --- brave env ---" "$HOME/.bashrc"'
if [ -f "$HOME/.dc/github/.env" ]; then
  check "bashrc: github env loads" bash -ic 'test -n "${GITHUB_TOKEN:-}"'
fi
check "locale: en_US.utf8" bash -c "locale -a | grep -qi en_US"

rm -f "$agents_file" "$agents_err"
if [ "$fail" -ne 0 ]; then echo "SMOKE FAILED"; exit 1; fi
echo "SMOKE PASSED"
EOS
}

run_paste() {
  local cid
  cid="$(container_id)"
  say "T7 PTY paste smoke"
  python3 "$SCRIPT_DIR/paste-smoke.py" --container-id "$cid"
}

run_idempotent() {
  local cid before after state epoch_before epoch_after epoch_delta
  cid="$(container_id)"
  say "T5 post-create idempotency"
  state='
  wc -l < "$HOME/.bashrc"
  grep -c "^# --- " "$HOME/.bashrc" || true
  readlink -f /etc/localtime
  stat -c %i /etc/localtime
  cat /etc/timezone 2>/dev/null || true
'
  epoch_before="$(devcontainer exec --container-id "$cid" -- date +%s)"
  before="$(devcontainer exec --container-id "$cid" -- bash -c "$state")"
  for i in 1 2; do
    if ! devcontainer exec --container-id "$cid" -- bash -c 'cd /workspace && bash .devcontainer/post-create.sh' \
        >"$COPY/post-create-$i.stdout" 2>"$COPY/post-create-$i.stderr"; then
      tail -80 "$COPY/post-create-$i.stderr" >&2 || true
      tail -80 "$COPY/post-create-$i.stdout" >&2 || true
      die "manual post-create run $i failed"
    fi
  done
  after="$(devcontainer exec --container-id "$cid" -- bash -c "$state")"
  epoch_after="$(devcontainer exec --container-id "$cid" -- date +%s)"
  [ "$before" = "$after" ] || die ".bashrc or timezone state changed after repeated post-create"
  epoch_delta=$((epoch_after - epoch_before))
  [ "$epoch_delta" -ge 0 ] && [ "$epoch_delta" -lt 120 ] \
    || die "system clock jumped during post-create (${epoch_delta}s)"
  echo 'PASS: post-create is idempotent'
}

run_recreate() {
  local cid
  say "T5b container recreate with persistent volumes"
  run_up
  cid="$(container_id)"
  # Write a sentinel into the persisted settings volume; the second up keeps
  # named volumes, so it must survive.
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
mkdir -p "$HOME/.config/opencode"
printf '%s\n' '{"theme":{"name":"smoke-sentinel"}}' > "$HOME/.config/opencode/cli.json"
EOS
  run_up
  cid="$(container_id)"
  say "T5b recreate persistence assertions"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
cli="$HOME/.config/opencode/cli.json"
if grep -qF 'smoke-sentinel' "$cli" 2>/dev/null; then
  pass "recreate: cli.json sentinel survived"
else
  bad "recreate: cli.json sentinel lost"
fi
for link in agents/orchestrator.md agents/design-intelligent.md agents/implementer-intelligent.md skills/orchestration; do
  target="$(readlink "$HOME/.config/opencode/$link" 2>/dev/null || true)"
  case "$target" in
    /workspace/.opencode/*) pass "recreate: $link link" ;;
    *) bad "recreate: $link is not a control-plane symlink (got '${target:-missing}')" ;;
  esac
done
if [ "$fail" -ne 0 ]; then echo "RECREATE FAILED"; exit 1; fi
echo "RECREATE PASSED"
EOS
  run_smoke
}

run_fresh() {
  local cid vols vol
  cid="$(container_id)"
  say "T6 fresh-volume test"
  vols="$(docker inspect "$cid" --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}')"
  docker rm -f "$cid" >/dev/null 2>&1 || true
  for vol in $vols; do
    case "$vol" in
      "$PREFIX"*|dind-var-lib-docker-*)
        docker volume rm "$vol" >/dev/null 2>&1 || true
        if docker volume inspect "$vol" >/dev/null 2>&1; then
          die "failed to remove test volume: $vol"
        fi
        ;;
    esac
  done
  if docker volume ls -q 2>/dev/null | grep -q "^${PREFIX}"; then
    die "test volumes remain after cleanup"
  fi
  rm -f "$COPY/.dc-smoke-container-id"
  run_up
  cid="$(container_id)"
  say "T6 fresh-volume assertions"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
if test ! -e "$HOME/.config/opencode/cli.json"; then
  pass "fresh: settings volume starts empty"
else
  bad "fresh: cli.json exists in a fresh settings volume"
fi
owner="$(stat -c '%U' "$HOME/.config/opencode" 2>/dev/null || true)"
if [ "$owner" = developer ]; then
  pass "fresh: settings directory owned by developer"
else
  bad "fresh: settings directory owner is '${owner:-missing}'"
fi
if [ "$fail" -ne 0 ]; then echo "FRESH FAILED"; exit 1; fi
echo "FRESH PASSED"
EOS
  run_smoke
}

run_tz() {
  last_copy
  local cid
  TZ_JSON_BACKUP="$COPY/.devcontainer/devcontainer.json.tz-backup"
  cp "$COPY/.devcontainer/devcontainer.json" "$TZ_JSON_BACKUP"
  trap 'cp "$COPY/.devcontainer/devcontainer.json.tz-backup" "$COPY/.devcontainer/devcontainer.json"; rm -f "$COPY/.devcontainer/devcontainer.json.tz-backup"' EXIT

  python3 - "$COPY/.devcontainer/devcontainer.json" <<'PY'
import json, sys
p = sys.argv[1]
with open(p) as f:
    d = json.load(f)
d.setdefault('containerEnv', {})['TZ'] = 'Asia/Tokyo'
with open(p, 'w') as f:
    json.dump(d, f, indent=2)
    f.write('\n')
PY

  say "T8 timezone override"
  run_up skip
  cid="$(container_id)"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$n"; else bad "$n"; fi; }
check_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then pass "$n"; else bad "$n (expected '$e', got '$a')"; fi; }

check_eq "tz override pre: env" Asia/Tokyo "${TZ:-}"
tz_arg="$(sed -n 's/^ARG TZ=//p' /workspace/.devcontainer/Dockerfile | head -1 | tr -d '"')"
check "tz override pre: image localtime is still the image default" \
  cmp -s /etc/localtime "/usr/share/zoneinfo/$tz_arg"
if [ "$fail" -ne 0 ]; then echo "TZ PRE-SMOKE FAILED"; exit 1; fi
echo "TZ PRE-SMOKE PASSED"
EOS

  say "T8 timezone override with post-create"
  run_up
  cid="$(container_id)"
  devcontainer exec --container-id "$cid" -- bash -s <<'EOS'
set -uo pipefail
fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fail=1; }
check() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$n"; else bad "$n"; fi; }
check_eq() { local n="$1" e="$2" a="$3"; if [ "$e" = "$a" ]; then pass "$n"; else bad "$n (expected '$e', got '$a')"; fi; }

check_eq "tz override: env" Asia/Tokyo "${TZ:-}"
check "tz override: zoneinfo" test -f /usr/share/zoneinfo/Asia/Tokyo
check "tz override: localtime" cmp -s /etc/localtime /usr/share/zoneinfo/Asia/Tokyo
check_eq "tz override: /etc/timezone" Asia/Tokyo "$(cat /etc/timezone)"
check_eq "tz override: offset" +0900 \
  "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
check_eq "tz override: clean env" +0900 \
  "$(env -i PATH=/usr/bin:/bin date -d '2026-07-01 12:00:00 UTC' +%z)"

before_localtime="$(readlink -f /etc/localtime)"
before_timezone="$(cat /etc/timezone 2>/dev/null || true)"
for bad_tz in 'Not/AZone' 'America/Los Angeles' 'PST' 'America' 'Etc' '' '../etc/passwd' \
    'localtime' 'leapseconds' 'posixrules' '../../../etc/passwd' \
    '/usr/share/zoneinfo/America/Los_Angeles' 'America//Los_Angeles' 'America/Los_Angeles/'; do
  if env TZ="$bad_tz" bash -c 'cd /workspace && bash .devcontainer/post-create.sh' \
      >"$HOME/.tz-invalid.log" 2>&1; then
    bad "tz invalid '$bad_tz' accepted"
  else
    pass "tz invalid '$bad_tz' rejected"
  fi
  check "tz invalid '$bad_tz' message" \
    grep -q 'Invalid TZ' "$HOME/.tz-invalid.log"
  check_eq "tz invalid '$bad_tz' did not mutate localtime" \
    "$before_localtime" "$(readlink -f /etc/localtime)"
  check_eq "tz invalid '$bad_tz' did not mutate /etc/timezone" \
    "$before_timezone" "$(cat /etc/timezone 2>/dev/null || true)"
done

if env TZ=$'America/Los_Angeles\n' bash -c 'cd /workspace && bash .devcontainer/post-create.sh' \
    >"$HOME/.tz-invalid.log" 2>&1; then
  bad "tz invalid multiline accepted"
else
  pass "tz invalid multiline rejected"
fi
check_eq "tz invalid multiline did not mutate localtime" \
  "$before_localtime" "$(readlink -f /etc/localtime)"
check_eq "tz invalid multiline did not mutate /etc/timezone" \
  "$before_timezone" "$(cat /etc/timezone 2>/dev/null || true)"

for good_tz in 'US/Pacific' 'Etc/GMT+5' 'MST7MDT'; do
  if env TZ="$good_tz" bash -c 'cd /workspace && bash .devcontainer/post-create.sh' \
      >"$HOME/.tz-valid.log" 2>&1; then
    pass "tz valid '$good_tz' accepted"
  else
    bad "tz valid '$good_tz' rejected"
  fi
  check_eq "tz valid '$good_tz' /etc/timezone" "$good_tz" \
    "$(cat /etc/timezone 2>/dev/null || true)"
  check "tz valid '$good_tz' localtime" \
    cmp -s /etc/localtime "/usr/share/zoneinfo/$good_tz"
  check_eq "tz valid '$good_tz' offset" \
    "$(TZ="$good_tz" date -d '2026-07-01 12:00:00 UTC' +%z)" \
    "$(env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"
done

if env TZ=Asia/Tokyo bash -c 'cd /workspace && bash .devcontainer/post-create.sh' \
    >"$HOME/.tz-valid.log" 2>&1; then
  pass "tz valid restore accepted"
else
  bad "tz valid restore rejected"
fi
check_eq "tz valid restore /etc/timezone" Asia/Tokyo \
  "$(cat /etc/timezone 2>/dev/null || true)"
check "tz valid restore localtime" cmp -s /etc/localtime /usr/share/zoneinfo/Asia/Tokyo

if [ "$fail" -ne 0 ]; then echo "TZ SMOKE FAILED"; exit 1; fi
echo "TZ SMOKE PASSED"
EOS

  check_eq_host "tz override: docker exec env" Asia/Tokyo "$(docker exec "$cid" printenv TZ)"
  check_eq_host "tz override: docker exec offset" +0900 \
    "$(docker exec "$cid" env -u TZ date -d '2026-07-01 12:00:00 UTC' +%z)"

  cp "$TZ_JSON_BACKUP" "$COPY/.devcontainer/devcontainer.json"
  rm -f "$TZ_JSON_BACKUP"
  trap - EXIT
}

run_cleanup() {
  last_copy
  local cid vols vol
  if [ -f "$COPY/.dc-smoke-container-id" ]; then
    cid="$(cat "$COPY/.dc-smoke-container-id")"
    vols="$(docker inspect "$cid" --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{end}}{{end}}' 2>/dev/null || true)"
    docker rm -f "$cid" >/dev/null 2>&1 || true
    for vol in $vols; do
      case "$vol" in
        "$PREFIX"*|dind-var-lib-docker-*) docker volume rm "$vol" >/dev/null 2>&1 || true ;;
      esac
    done
  fi
  for vol in $(docker volume ls -q 2>/dev/null | grep "^${PREFIX}" || true); do
    docker volume rm "$vol" >/dev/null 2>&1 || true
  done
  if docker volume ls -q 2>/dev/null | grep -q "^${PREFIX}"; then
    die "test volumes remain after cleanup"
  fi
  rm -rf -- "$COPY"
  rm -f "$LAST_COPY_FILE"
  echo 'PASS: cleaned up disposable copy, container, and test volumes'
}

case "$MODE" in
  guard) run_guard_test ;;
  static) run_static ;;
  app-token) run_app_token ;;
  build) run_static; run_build ;;
  pre) last_copy; run_up skip; run_pre_smoke ;;
  up) last_copy; run_up; run_smoke ;;
  smoke) last_copy; run_smoke ;;
  smoke-real) run_smoke ;;
  paste) last_copy; run_paste ;;
  paste-real) run_paste ;;
  idempotent) last_copy; run_idempotent ;;
  recreate) last_copy; run_recreate ;;
  fresh) last_copy; run_fresh ;;
  tz) last_copy; run_tz ;;
  cleanup) run_cleanup ;;
  all)
    run_guard_test
    run_static
    run_app_token
    run_build
    run_up skip
    run_pre_smoke
    run_up
    run_smoke
    run_paste
    run_idempotent
    run_recreate
    run_fresh
    run_tz
    ;;
  *) die "unknown mode: $MODE (use guard|static|app-token|build|pre|up|smoke|smoke-real|paste|paste-real|idempotent|recreate|fresh|tz|cleanup|all)" ;;
esac
