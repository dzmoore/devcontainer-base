#!/usr/bin/env bash
# Focused smoke test for the documentation after the OpenSpec and Node/nvm
# migrations: README.md, NOTICE, and the migration notes must describe the
# image-provided toolchain and carry no vendored Superpowers runtime.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$SCRIPT_DIR/.." && pwd)}"
cd "$REPO"

fail=0
pass() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*" >&2; fail=1; }

contains() {
  local path="$1" needle="$2" label="$3"
  if [ -f "$path" ] && grep -qF -- "$needle" "$path"; then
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

# Extract the contiguous path-table rows that immediately follow `### Files`.
# The section ends at the next `##` or `###` heading, and the scan stops at the
# first non-row line after the rows, so a table in a later section cannot leak
# into the path-existence check.
files_section_paths() {
  awk '
    $0 == "### Files" { in_files = 1; next }
    in_files && (/^## / || /^### /) { exit }
    in_files && started == 0 && /^[[:space:]]*$/ { next }
    in_files && started == 0 && /^\|/ {
      if ($0 ~ /^\| `[^`]+` \|/) { started = 1; print }
      next
    }
    in_files && started == 0 { exit }
    in_files && $0 ~ /^\| `[^`]+` \|/ { print; next }
    in_files { exit }
  ' "$1" | sed -n 's/^| `\([^`]*\)` |.*$/\1/p'
}

# GitHub-style heading anchors: lowercase, drop punctuation, spaces to hyphens.
heading_anchors() {
  local heading
  while IFS= read -r heading; do
    printf '%s\n' "$heading" | tr '[:upper:]' '[:lower:]' |
      sed -E 's/[^a-z0-9 _-]//g; s/ +/-/g; s/^-+//; s/-+$//'
  done < <(sed -nE 's/^#{1,6}[[:space:]]+(.*)$/\1/p' "$1")
}

# Every in-page link in the README, and every README link into an anchored
# heading of a docs file, must resolve.
check_anchor_links() {
  local md="$1" link file anchor anchors
  anchors="$(heading_anchors "$md")"
  while IFS= read -r link; do
    [ -n "$link" ] || continue
    anchor="${link#*#}"
    if printf '%s\n' "$anchors" | grep -xF -- "$anchor" >/dev/null; then
      pass "$md anchor #$anchor resolves"
    else
      bad "$md anchor #$anchor does not resolve"
    fi
  done < <(grep -oE '\]\(#[^)]+\)' "$md" |
    sed -e 's/^](#//' -e 's/)$//' || true)

  while IFS= read -r link; do
    [ -n "$link" ] || continue
    file="${link%%#*}"
    anchor="${link#*#}"
    if [ ! -f "$file" ]; then
      bad "README.md anchor target exists ($file missing)"
      continue
    fi
    if heading_anchors "$file" | grep -xF -- "$anchor" >/dev/null; then
      pass "README.md anchor $file#$anchor resolves"
    else
      bad "README.md anchor $file#$anchor does not resolve"
    fi
  done < <(grep -oE '\]\(docs/[^)#]*#[^)]+\)' "$md" |
    sed -e 's/^](//' -e 's/)$//' || true)
}

readme="README.md"
configuration="docs/configuration.md"
testing="docs/testing.md"
troubleshooting="docs/troubleshooting.md"
if [ ! -f "$readme" ]; then
  bad "README.md exists"
  echo "DOCS SMOKE FAILED" >&2
  exit 1
fi
pass "README.md exists"

for doc in "$configuration" "$testing" "$troubleshooting"; do
  if [ -f "$doc" ]; then
    pass "$doc exists"
  else
    bad "$doc exists ($doc missing)"
  fi
done

# The README is the landing page; it links the three reference documents.
for doc in "$configuration" "$testing" "$troubleshooting"; do
  contains "$readme" "$doc" "README.md links $doc"
done

# 1. The README describes the OpenSpec flow and the pinned version.
for needle in 'openspec init' 'OpenSpec 2.1.1' 'openspec archive' '26.13.1'; do
  contains "$readme" "$needle" "README.md contains $needle"
done
contains "$readme" \
  'openspec init --tools opencode --scope project --profile core' \
  "README.md contains the full openspec init command"

# 1b. The README attributes the Node toolchain to the image: pinned nvm and
#     Node and the standalone OpenSpec binary. The deep nvm/pnpm detail lives
#     in Configuration.
for needle in \
  '0.41.0' \
  'nvm' \
  'standalone' \
  '/usr/local/bin/openspec'; do
  contains "$readme" "$needle" "README.md contains $needle"
done
for needle in \
  '/home/developer/.nvm' \
  'NVM_NO_SOURCE_FALLBACK' \
  'npm install -g pnpm'; do
  contains "$configuration" "$needle" "docs/configuration.md contains $needle"
done

# 1c. The README still lists the nine remaining Dev Container Features.
for needle in \
  'Go' \
  'kubectx' \
  'fzf' \
  'Bun' \
  'uv' \
  'kind' \
  'Docker-in-Docker' \
  'Python' \
  'GitHub CLI'; do
  contains "$readme" "$needle" "README.md names the $needle feature"
done

# 1d. The stale Node-feature and npm-install claims are gone from the README.
for needle in \
  'Language runtime versions are provided by Dev Container Features' \
  '@fission-ai/openspec@2.1.1' \
  'OpenSpec requires Node.js 22.20'; do
  absent "$readme" "$needle" "README.md does not contain $needle"
done

# 1e. The README's three OpenCode version literals track the Dockerfile pin.
#     Derive the expected version from the build arg so the docs cannot drift
#     from the image again.
dockerfile=".devcontainer/Dockerfile"
if [ ! -f "$dockerfile" ]; then
  bad "Dockerfile exists ($dockerfile missing)"
else
  opencode_version="$(sed -n 's/^ARG OPENCODE_VERSION=//p' "$dockerfile" |
    head -n 1)"
  if [ -z "$opencode_version" ]; then
    bad "Dockerfile pins a non-empty OPENCODE_VERSION"
  else
    pass "Dockerfile pins OPENCODE_VERSION ($opencode_version)"
    contains "$readme" "OpenCode-${opencode_version}-" \
      "README.md badge names OpenCode ${opencode_version}"
    contains "$readme" "| **AI & workflow** | OpenCode ${opencode_version}," \
      "README.md AI & workflow row names OpenCode ${opencode_version}"
    contains "$readme" \
      "| [OpenCode](https://opencode.ai) | \`${opencode_version}\` |" \
      "README.md pinned-tools table names OpenCode ${opencode_version}"
  fi
fi

# 1e-bis. The Change tool versions section documents the OpenCode 2.6.x
#         Linux x64 CPU floor and the rebuild/reload rollout note.
tool_versions_section="$(awk '
  $0 == "## Change tool versions" { in_section = 1; next }
  in_section && /^## / { exit }
  in_section { print }
' "$configuration")"
for needle in 'SSE4.2+POPCNT' 'opencode reload'; do
  if printf '%s\n' "$tool_versions_section" | grep -qF -- "$needle"; then
    pass "docs/configuration.md Change tool versions contains $needle"
  else
    bad "docs/configuration.md Change tool versions contains $needle (missing in '## Change tool versions')"
  fi
done
if printf '%s\n' "$tool_versions_section" | grep -qiE 'rebuild' &&
   printf '%s\n' "$tool_versions_section" | grep -qiE 'recreat'; then
  pass "docs/configuration.md Change tool versions documents rebuild and recreate"
else
  bad "docs/configuration.md Change tool versions documents rebuild and recreate"
fi

# 1f. The base is rootless: its planning root is the configured drafting store
#     root, not a local openspec/ tree. The control-plane section resolves the
#     store root and store ID and does not tell the base to run openspec init;
#     the adopter section owns that instruction.
control_plane_section="$(sed -n '/^### Control plane and agent workflow$/,/^### /p' "$readme")"
for needle in 'drafting path --store-root' 'drafting path --store' '--store'; do
  if printf '%s\n' "$control_plane_section" | grep -qF -- "$needle"; then
    pass "README control-plane section contains $needle"
  else
    bad "README control-plane section contains $needle (missing in '### Control plane and agent workflow')"
  fi
done
if printf '%s\n' "$control_plane_section" | grep -qF -- 'openspec init'; then
  bad "README control-plane section does not run openspec init in the base"
else
  pass "README control-plane section does not run openspec init in the base"
fi

# 1g. The README names the drafting repository as a container of stores and
#     documents store_path, the stores/<store-id>/ layout, and the migration
#     note that moves a checkout off the base root.
for needle in \
  'rootless' \
  'container of stores' \
  'store_path' \
  'stores/<store-id>/' \
  'docs/migrations/2026-12-07-drafting-store.md'; do
  contains "$readme" "$needle" "README.md contains $needle"
done

# 1h. The old store-optional base language is gone.
for needle in \
  'store-optional' \
  'keeps its own `openspec/` root'; do
  absent "$readme" "$needle" "README.md does not contain $needle"
done

# 2. The vendored Superpowers runtime is gone from the README.
for needle in \
  'superpowers.lock' \
  'superpowers-local.patch' \
  'update-superpowers.sh' \
  'Vendored Superpowers'; do
  absent "$readme" "$needle" "README.md does not contain $needle"
done

# 3. The README path table is rootless: it has no base openspec/ row and still
#    names the generated skills directory.
if grep -qF '| `openspec/` |' "$readme"; then
  bad "README.md path table does not name openspec/"
else
  pass "README.md path table does not name openspec/"
fi
if grep -qF '| `.agents/skills/` |' "$readme"; then
  pass "README.md path table names .agents/skills/"
else
  bad "README.md path table names .agents/skills/"
fi

# 4. NOTICE attributes OpenSpec and no longer attributes Superpowers.
notice="NOTICE"
if [ ! -f "$notice" ]; then
  bad "NOTICE exists"
else
  pass "NOTICE exists"
  contains "$notice" 'OpenSpec' "NOTICE attributes OpenSpec"
  contains "$notice" 'Copyright (c) 2025 FISSION AI INC' \
    "NOTICE uses the upstream OpenSpec copyright line"
  absent "$notice" 'Superpowers' "NOTICE does not attribute Superpowers"
fi

# 5. The migration note exists and documents initialization and rollback.
migration="docs/migrations/2026-11-20-openspec.md"
if [ ! -f "$migration" ]; then
  bad "migration note exists ($migration missing)"
else
  pass "migration note exists"
  contains "$migration" 'openspec init' "migration note names openspec init"
  contains "$migration" '2.1.1' "migration note names OpenSpec 2.1.1"
  contains "$migration" '22.20' "migration note names Node.js 22.20"
  if grep -qiE 'rollback' "$migration" &&
     grep -qiE 'restore (the )?previous commit|revert' "$migration"; then
    pass "migration note documents rollback"
  else
    bad "migration note documents rollback"
  fi
  rollback_section="$(sed -n '/^## Rollback$/,$p' "$migration")"
  if printf '%s\n' "$rollback_section" |
     grep -qF -e '902f90c' -e 'before step 1'; then
    pass "migration rollback names the pre-migration commit or before step 1"
  else
    bad "migration rollback names the pre-migration commit or before step 1"
  fi
fi

# 5b. The Node/nvm migration note exists, documents the image-provided
#     toolchain and breaking change, and carries a rollback path. The content
#     assertions run even when the file is missing so RED names every gap.
node_migration="docs/migrations/2026-11-21-node-nvm.md"
if [ ! -f "$node_migration" ]; then
  bad "Node migration note exists ($node_migration missing)"
else
  pass "Node migration note exists"
fi
for needle in \
  '26.13.1' \
  '0.41.0' \
  '2.1.1' \
  'npm install -g pnpm' \
  '--remove-existing-container' \
  'nvm use' \
  'NVM_NO_SOURCE_FALLBACK'; do
  contains "$node_migration" "$needle" "Node migration note contains $needle"
done
if [ -f "$node_migration" ] &&
   grep -qF 'Rollback' "$node_migration" &&
   grep -qiE 'revert|before step 1' "$node_migration"; then
  pass "Node migration note documents rollback"
else
  bad "Node migration note documents rollback"
fi

# 5c. The README path table links the Node/nvm migration note. Scope the grep
#     to the `### Files` section so a row elsewhere cannot satisfy it.
readme_files_section="$(files_section_paths "$readme")"
if printf '%s\n' "$readme_files_section" |
   grep -xF 'docs/migrations/2026-11-21-node-nvm.md' >/dev/null; then
  pass "README.md path table names docs/migrations/2026-11-21-node-nvm.md"
else
  bad "README.md path table names docs/migrations/2026-11-21-node-nvm.md"
fi

# 5d. The drafting-store migration note exists, documents the rootless base,
#     the untracked store config, ensure/check, --store routing, the
#     no-openspec rule, and a git-revert rollback. The marker assertions run
#     even when the file is missing so RED names every gap.
drafting_migration="docs/migrations/2026-12-07-drafting-store.md"
if [ ! -f "$drafting_migration" ]; then
  bad "migration note exists ($drafting_migration missing)"
else
  pass "migration note exists"
fi
for needle in \
  'rootless' \
  'drafting path --store-root' \
  'drafting path --store' \
  '.devcontainer/drafting.example.json' \
  '.devcontainer/drafting.json' \
  'untracked' \
  '"store"' \
  '"store_path"' \
  'drafting ensure' \
  'drafting check' \
  'openspec new change' \
  'openspec status' \
  'openspec validate' \
  'openspec archive' \
  '--store' \
  'never run `openspec init`' \
  'no `openspec/` root' \
  'git revert' \
  '<owner>/<name>' \
  '<store-id>'; do
  contains "$drafting_migration" "$needle" \
    "drafting migration note contains $needle"
done
if [ -f "$drafting_migration" ] &&
   sed -n '/^## Rollback$/,$p' "$drafting_migration" |
   grep -qF 'git revert'; then
  pass "drafting migration rollback names git revert"
else
  bad "drafting migration rollback names git revert"
fi

# 5e. The README path table links the drafting-store migration note. Scope the
#     grep to the `### Files` section so a row elsewhere cannot satisfy it.
if printf '%s\n' "$readme_files_section" |
   grep -xF 'docs/migrations/2026-12-07-drafting-store.md' >/dev/null; then
  pass "README.md path table names docs/migrations/2026-12-07-drafting-store.md"
else
  bad "README.md path table names docs/migrations/2026-12-07-drafting-store.md"
fi

# 6. Every README path-table entry that the static suite requires exists.
#    research/ and repos/ are gitignored runtime directories created outside a
#    fresh clone, so the table names them but the static suite does not require
#    them.
missing=0
while IFS= read -r path; do
  case "$path" in
    research/ | repos/ | .drafting/ | .devcontainer/drafting.json | .devcontainer/.drafting.lock) continue ;;
  esac
  if [ -e "$path" ]; then
    pass "README path-table entry exists: $path"
  else
    bad "README path-table entry exists ($path missing)"
    missing=1
  fi
done < <(files_section_paths "$readme")
if [ "$missing" -eq 0 ]; then
  pass "README path-table entries required by the static suite exist"
fi

# 6a. Regression: a table row in a later section must not be extracted. Insert
#     a scratch `##` section with a row before the heading that follows Files,
#     so the section-boundary stop is exercised.
files_regression="$(mktemp)"
awk '
  $0 == "### Files" { in_files = 1; print; next }
  in_files && /^### / && !inserted {
    print "## Regression scratch"
    print ""
    print "| `docs-smoke/scratch-missing.md` | regression row |"
    print ""
    inserted = 1
  }
  { print }
' "$readme" >"$files_regression"
if files_section_paths "$files_regression" |
   grep -xF 'docs-smoke/scratch-missing.md' >/dev/null; then
  bad "README path-table extraction ignores a later table row"
else
  pass "README path-table extraction ignores a later table row"
fi
rm -f "$files_regression"

# 7. The drafting repository contract: the helper and its commands, the tracked
#    example and untracked config, the store model and routing, the local
#    fallback, optional read-only references, and the Beads boundary. These
#    markers come from DOCS-CONTRACT.md; the copy-writer owns the prose, so each
#    missing marker is a normal FAIL rather than an early exit.
for needle in \
  '.devcontainer/bin/drafting' \
  '`init`' \
  '`use-local`' \
  '`status`' \
  '`path`' \
  '`ensure`' \
  '`check`' \
  '.devcontainer/drafting.example.json' \
  'tracked' \
  'placeholder' \
  '.devcontainer/drafting.json' \
  'untracked' \
  'mode 600' \
  'git-ignored' \
  'no `store:` line' \
  'control-plane' \
  'openspec/' \
  'OpenSpec store' \
  '.openspec-store/store.yaml' \
  'committed' \
  'version: 1' \
  'machine registration' \
  'outside the repository' \
  'never committed' \
  'drafting path --store' \
  'store ID' \
  'layout' \
  '--docs' \
  '--specs' \
  '--changes' \
  '--issues' \
  '--ledger' \
  '--store' \
  'openspec new change' \
  'openspec status' \
  'openspec validate' \
  'openspec archive' \
  'openspec store setup' \
  'openspec store register' \
  'openspec store doctor' \
  'drafting init --repo <owner>/<name>' \
  '--init-store' \
  'private visibility' \
  'never silently' \
  'drafting init --local' \
  'drafting use-local' \
  '.drafting/' \
  'mode 700' \
  'ignored by Git' \
  'local-only' \
  'unbacked' \
  'unsynced' \
  'project root' \
  'host-init.sh' \
  'empty fallback' \
  'ignore rules' \
  'references:' \
  'optional' \
  'read-only' \
  'openspec/config.yaml' \
  '2.1.1' \
  'beta' \
  'fails closed' \
  'Beads' \
  'Dolt'; do
  contains "$configuration" "$needle" \
    "docs/configuration.md documents drafting marker: $needle"
done

# 7b. The multi-repository detail stays in the README with the repo helper.
for needle in \
  'repo visibility <owner>/<name>' \
  'additive' \
  'private-visibility'; do
  contains "$readme" "$needle" "README.md documents repo marker: $needle"
done

# 7c. The Beads ledger contract: the helper and its commands, the store
#     provenance rule, the version range, and the manual pilot. The copy-writer
#     owns the prose, so each missing marker is a normal FAIL.
for needle in \
  '.devcontainer/bin/beads' \
  'beads init' \
  'beads status' \
  'beads ready' \
  'beads sync' \
  'beads bootstrap' \
  'beads doctor' \
  'beads issue' \
  '1.3.4' \
  '2.0' \
  'never installs' \
  '.beads/' \
  'Dolt' \
  'drafting.privateRemote' \
  'fallback' \
  'manual gate'; do
  contains "$configuration" "$needle" \
    "docs/configuration.md documents Beads marker: $needle"
done

# 7d. The testing and troubleshooting references carry their operating detail.
for needle in \
  'devcontainer-smoke.sh static' \
  'smoke-real' \
  'Full suite' \
  'Test modes'; do
  contains "$testing" "$needle" "docs/testing.md contains $needle"
done
for needle in \
  'config.lock' \
  'gh-app-token' \
  'dubious ownership' \
  '--frozen-lockfile'; do
  contains "$troubleshooting" "$needle" "docs/troubleshooting.md contains $needle"
done

# 7e. Public documentation carries no real token shape or credential-bearing
#     URL. The existing GITHUB_TOKEN example value is a placeholder, not a
#     token. Private repository-name scanning is the static-privacy gate
#     (task 11.2).
token_re='gh[p]_[A-Za-z0-9]{36}|github_''pat_[A-Za-z0-9_]{60,}|AK[I]A[0-9A-Z]{16}'
for doc in "$readme" "$configuration" "$testing" "$troubleshooting"; do
  if [ -f "$doc" ] && grep -qE -- "$token_re" "$doc"; then
    bad "$doc carries no token shape"
  else
    pass "$doc carries no token shape"
  fi
  if [ -f "$doc" ] &&
     grep -qE 'https?://[^/@[:space:]]+:[^/@[:space:]]+@' "$doc"; then
    bad "$doc carries no credential-bearing URL"
  else
    pass "$doc carries no credential-bearing URL"
  fi
done
if [ -f "$drafting_migration" ]; then
  if grep -qE -- "$token_re" "$drafting_migration"; then
    bad "drafting migration note carries no token shape"
  else
    pass "drafting migration note carries no token shape"
  fi
  if grep -qE 'https?://[^/@[:space:]]+:[^/@[:space:]]+@' \
    "$drafting_migration"; then
    bad "drafting migration note carries no credential-bearing URL"
  else
    pass "drafting migration note carries no credential-bearing URL"
  fi
fi

# 7f. Task 8.1: the configuration reference carries the agent-model split, the
#     installed Beads helper's issue subcommand (added to the Beads loop above),
#     and the persisted settings volume with no seeding and the reset path; the
#     testing reference names the host-init smoke test. The copy-writer owns the
#     prose, so each missing marker is a normal FAIL.
for needle in \
  'opencode-go/glm-5.3-flash' \
  'opencode-go/deepseek-v4.1-flash' \
  'opencode-go/deepseek-v4.1-flash#max' \
  'opencode-go/kimi-k3.2-flash' \
  'opencode-go/kimi-k3.2-flash#max' \
  'design-intelligent' \
  'implementer-intelligent'; do
  contains "$configuration" "$needle" \
    "docs/configuration.md documents the model split marker: $needle"
done
for needle in 'other eight agents' 'Nine agent definitions' 'eight subagents'; do
  absent "$readme" "$needle" "README.md does not contain old count $needle"
done
for needle in \
  'opencode-config' \
  '~/.config/opencode' \
  'docker volume rm opencode-config'; do
  contains "$configuration" "$needle" \
    "docs/configuration.md documents the persistence marker: $needle"
done
if [ -f "$configuration" ] &&
   grep -qiE 'no seed|not seeded|never seeded|unseeded|starts empty|starts out empty' \
     "$configuration"; then
  pass "docs/configuration.md documents that the settings volume is not seeded"
else
  bad "docs/configuration.md documents that the settings volume is not seeded"
fi
contains "$testing" 'test/host-init-test.sh' \
  "docs/testing.md names test/host-init-test.sh"

# 7g. Task 8.2: the README documents the persisted settings volume, its reset
#     path, and the installed Beads version; troubleshooting carries the
#     one-time git trust bootstrap for a pre-change checkout and the actionable
#     ownership fix for the `.drafting` fallback.
for needle in \
  'opencode-config' \
  'docker volume rm opencode-config'; do
  contains "$readme" "$needle" "README.md contains $needle"
done
contains "$readme" '1.3.4' "README.md states the image installs bd 1.3.4"
if [ -f "$troubleshooting" ] &&
   grep -qF -e 'git config --global --add safe.directory /workspace' \
     -e 'git -c safe.directory=/workspace -C /workspace pull' \
     "$troubleshooting"; then
  pass "docs/troubleshooting.md documents the one-time git trust bootstrap"
else
  bad "docs/troubleshooting.md documents the one-time git trust bootstrap (missing the bootstrap command)"
fi
if [ -f "$troubleshooting" ] &&
   grep -F 'sudo chown -R' "$troubleshooting" | grep -qF '.drafting'; then
  pass "docs/troubleshooting.md gives the actionable .drafting ownership fix"
else
  bad "docs/troubleshooting.md gives the actionable .drafting ownership fix (missing 'sudo chown -R ... .drafting')"
fi

# 7h. Task 3.1: the dated tier cost reference under the agent-model section
#     and the README tier summary, link, and cleaned delegation wording. The
#     copy-writer owns the prose, so missing markers are normal FAILs.
model_section="$(awk '
  $0 == "## Change an agent model" { in_section = 1; next }
  in_section && /^## / { exit }
  in_section { print }
' "$configuration")"
tier_heading='### Design and implementation model tiers'
if printf '%s\n' "$model_section" | grep -qxF -- "$tier_heading"; then
  pass "docs/configuration.md has $tier_heading under Change an agent model"
else
  bad "docs/configuration.md has $tier_heading under Change an agent model"
fi
tier_section="$(awk -v heading="$tier_heading" '
  $0 == heading { in_section = 1; next }
  in_section && (/^## / || /^### /) { exit }
  in_section { print }
' "$configuration")"
tier_flat="$(printf '%s\n' "$tier_section" | tr '\n' ' ' |
  sed 's/[[:space:]]\+/ /g')"
for needle in \
  '2026-12-28' \
  'user-provided' \
  'not independently' \
  'Artificial Analysis' \
  '44' \
  '40' \
  '$1.64' \
  '$1.17' \
  '$100' \
  '$15' \
  '15%' \
  '$0.15' \
  '$0.60' \
  '$0.003' \
  '$0.30' \
  '$1.20' \
  '$0.006' \
  'cache write' \
  'weekdays' \
  '01:00-04:00' \
  '06:00-10:00' \
  'UTC' \
  'DeepSeek' \
  'clock' \
  'quota'; do
  if printf '%s\n' "$tier_flat" | grep -qiF -- "$needle"; then
    pass "docs/configuration.md tier section contains $needle"
  else
    bad "docs/configuration.md tier section contains $needle (missing in '$tier_heading')"
  fi
done
if printf '%s\n' "$tier_flat" |
   grep -qiE '\b(not|no)\b[^.]{0,100}\bquota\b|\bquota\b[^.]{0,100}\b(not|no)\b'; then
  pass "docs/configuration.md tier section says benchmark cost is not a quota draw"
else
  bad "docs/configuration.md tier section says benchmark cost is not a quota draw (need 'quota' near 'not'/'not measured')"
fi
if printf '%s\n' "$tier_flat" |
   grep -qiE '\b(not|never|rather than|instead of|regardless of)\b[^.]{0,80}\bclock\b|\bclock\b[^.]{0,80}\b(not|never)\b'; then
  pass "docs/configuration.md tier section says selection is not clock-based"
else
  bad "docs/configuration.md tier section says selection is not clock-based (need 'clock' near not/never/rather than)"
fi
if printf '%s\n' "$tier_flat" |
   grep -qiE '(cache write|cache-write)[^.]{0,120}\b(not|no)\b[^.]{0,40}\b(supplied|provided|given|invented|documented|listed)\b|\b(not|no)\b[^.]{0,40}\b(supplied|provided|given|invented|documented|listed)\b[^.]{0,120}(cache write|cache-write)'; then
  pass "docs/configuration.md tier section says DeepSeek cache-write price is not supplied"
else
  bad "docs/configuration.md tier section says DeepSeek cache-write price is not supplied (need cache write/cache-write near 'not supplied'/'not provided')"
fi

readme_control_section="$(sed -n '/^### Control plane and agent workflow$/,/^### /p' "$readme")"
readme_control_flat="$(printf '%s\n' "$readme_control_section" | tr '\n' ' ' |
  sed 's/[[:space:]]\+/ /g')"
if printf '%s\n' "$readme_control_flat" | grep -qiF -- 'economical default'; then
  pass "README control-plane section names the economical default tier"
else
  bad "README control-plane section names the economical default tier"
fi
if printf '%s\n' "$readme_control_flat" | grep -qiF -- 'economical-only override'; then
  pass "README control-plane section names the economical-only override"
else
  bad "README control-plane section names the economical-only override"
fi
if printf '%s\n' "$readme_control_flat" | grep -qiF -- 'high-complexity or high-risk'; then
  pass "README control-plane section names high-complexity/high-risk escalation"
else
  bad "README control-plane section names high-complexity/high-risk escalation"
fi
if printf '%s\n' "$readme_control_flat" |
   grep -qF -- 'docs/configuration.md#design-and-implementation-model-tiers'; then
  pass "README control-plane section links the dated tier reference"
else
  bad "README control-plane section links docs/configuration.md#design-and-implementation-model-tiers"
fi
if grep -qF '#max' "$readme"; then
  bad "README.md does not embed exact #max model selectors"
else
  pass "README.md does not embed exact #max model selectors"
fi
readme_flat="$(tr '\n' ' ' < "$readme" | sed 's/[[:space:]]\+/ /g')"
for removed in \
  'dispatch one `implementer` per task' \
  '`design` for options'; do
  if printf '%s\n' "$readme_flat" | grep -qiF -- "$removed"; then
    bad "README.md drops old unconditional delegation wording: $removed"
  else
    pass "README.md drops old unconditional delegation wording: $removed"
  fi
done

# 8. Every in-page README anchor and every README link to a docs heading
#    resolves. This covers the top navigation, the moved configuration anchors
#    (#drafting-repository, #host-mcp-and-agent-overrides, #github-app-tokens),
#    #optional-host-secrets, and the troubleshooting entries.
check_anchor_links "$readme"

if [ "$fail" -ne 0 ]; then
  echo "DOCS SMOKE FAILED" >&2
  exit 1
fi
echo "DOCS SMOKE PASSED"
