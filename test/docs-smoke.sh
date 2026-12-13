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

readme="README.md"
if [ ! -f "$readme" ]; then
  bad "README.md exists"
  echo "DOCS SMOKE FAILED" >&2
  exit 1
fi
pass "README.md exists"

# 1. The README describes the OpenSpec flow and the pinned version.
for needle in 'openspec init' 'OpenSpec 2.1.1' 'openspec archive' '26.13.1'; do
  contains "$readme" "$needle" "README.md contains $needle"
done
contains "$readme" \
  'openspec init --tools opencode --scope project --profile core' \
  "README.md contains the full openspec init command"

# 1b. The README attributes the Node toolchain to the image: pinned nvm and
#     Node, the per-user nvm directory, the no-source-fallback guard, the
#     standalone OpenSpec binary, and the pnpm replacement.
for needle in \
  '0.41.0' \
  'nvm' \
  '/home/developer/.nvm' \
  'NVM_NO_SOURCE_FALLBACK' \
  'standalone' \
  '/usr/local/bin/openspec' \
  'npm install -g pnpm'; do
  contains "$readme" "$needle" "README.md contains $needle"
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
readme_files_section="$(sed -n '/^### Files$/,/^### /p' "$readme")"
if printf '%s\n' "$readme_files_section" |
   grep -qF '| `docs/migrations/2026-11-21-node-nvm.md` |'; then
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
   grep -qF '| `docs/migrations/2026-12-07-drafting-store.md` |'; then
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
done < <(sed -n '/^### Files$/,/^### /p' "$readme" |
  sed -n 's/^| `\([^`]*\)` |.*$/\1/p')
if [ "$missing" -eq 0 ]; then
  pass "README path-table entries required by the static suite exist"
fi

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
  'repo visibility <owner>/<name>' \
  'additive' \
  'private-visibility' \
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
  contains "$readme" "$needle" "README.md documents drafting marker: $needle"
done

# 7a. The Beads ledger contract: the helper and its commands, the store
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
  '1.3.4' \
  '2.0' \
  'never installs' \
  '.beads/' \
  'Dolt' \
  'drafting.privateRemote' \
  'fallback' \
  'manual gate'; do
  contains "$readme" "$needle" "README.md documents Beads marker: $needle"
done

# 7b. Public documentation carries no real token shape or credential-bearing
#     URL. The existing GITHUB_TOKEN example value is a placeholder, not a
#     token. Private repository-name scanning is the static-privacy gate
#     (task 11.2).
token_re='gh[p]_[A-Za-z0-9]{36}|github_''pat_[A-Za-z0-9_]{60,}|AK[I]A[0-9A-Z]{16}'
if grep -qE -- "$token_re" "$readme"; then
  bad "README.md carries no token shape"
else
  pass "README.md carries no token shape"
fi
if grep -qE 'https?://[^/@[:space:]]+:[^/@[:space:]]+@' "$readme"; then
  bad "README.md carries no credential-bearing URL"
else
  pass "README.md carries no credential-bearing URL"
fi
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

if [ "$fail" -ne 0 ]; then
  echo "DOCS SMOKE FAILED" >&2
  exit 1
fi
echo "DOCS SMOKE PASSED"
