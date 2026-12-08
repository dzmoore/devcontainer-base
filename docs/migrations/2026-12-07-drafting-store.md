# Drafting store migration (2026-12-07)

This guide moves an existing `devcontainer-base` checkout from a local
`openspec/` root to a drafting store. The base is now rootless: its
control-plane specs and changes live in an OpenSpec store inside a drafting
repository, and every OpenSpec command for them passes `--store <store-id>`.
The guide covers the one-time config, the store checks, artifact routing, and
rollback. It uses placeholders only.

## Breaking change

`devcontainer-base` no longer carries an `openspec/` root or a local
`openspec/config.yaml`. The commit that contains this guide deletes the tracked
base root. A checkout with local artifact changes must copy them into the store
before it updates to that commit.

A missing store root stops the control plane; the control plane does not create
`openspec/` as a side effect. Every planning flow resolves the store root with
`drafting path --store-root` and reads changes under
`<store root>/openspec/changes/`.

The tracked `.devcontainer/drafting.example.json` is the placeholder example.
The real `.devcontainer/drafting.json` is untracked, git-ignored, and mode 600.

## Prerequisites

- OpenSpec 2.1.1 or newer with store support. The helper fails closed on an
  older CLI.
- A drafting repository that holds the store at
  `<drafting root>/stores/<store-id>/`, with an `openspec/` root and a committed
  `.openspec-store/store.yaml`.
- The base checkout at the commit that contains this guide.

If you do not have a store yet, create one in the drafting repository, register
it, and commit its metadata before continuing. Do not create the store in the
base checkout.

## Migrate a checkout

1. Resolve the store root and store ID from the helper:

   ```bash
   store_root="$(drafting path --store-root)"
   store_id="$(drafting path --store)"
   printf '%s\n' "$store_root" "$store_id"
   ```

   If the installed `drafting` symlink predates this change, run the same
   commands through the checkout copy (`./.devcontainer/bin/drafting path
   --store-root` and `./.devcontainer/bin/drafting path --store`), or rebuild
   and reopen the container so the installed command has the store layout and
   commands.

   `drafting path --store-root` prints the store root and exits 4 when no store
   is configured. Stop and fix the configuration instead of creating an
   `openspec/` root in the base.

2. Create the untracked config from the tracked example, then set the store
   fields:

   ```bash
   cp .devcontainer/drafting.example.json .devcontainer/drafting.json
   chmod 600 .devcontainer/drafting.json
   ```

   Set `"store": "<store-id>"` and
   `"store_path": "stores/<store-id>"` in `.devcontainer/drafting.json`, and
   replace `<owner>/<name>` and `/workspace/repos/<owner>/<name>` with the
   drafting repository. `store_path` is relative to the drafting root. Never
   commit the untracked file.

3. Materialize and check the store:

   ```bash
   drafting ensure
   drafting check
   ```

   `drafting ensure` clones a missing remote, registers or repairs the store,
   and creates the layout directories. `drafting check` prints `OK`, `WARN`,
   and `FAIL` lines; `drafting check --strict` treats a warning as a failure.
   A `WARN` about a local-only fallback means the checkout is using
   `.drafting/`, which is unbacked and unsynced.

4. Copy any uncommitted artifacts from the old base root into the store, then
   update the checkout to the commit that contains this guide. That commit
   deletes the base `openspec/` root. Confirm the base is rootless:

   ```bash
   test ! -d openspec
   ```

5. Route every OpenSpec command through the store:

   ```bash
   store_id="$(drafting path --store)"
   openspec new change <change> --store "$store_id"
   openspec status --change <change> --store "$store_id"
   openspec validate <change> --strict --store "$store_id"
   openspec archive <change> --store "$store_id"
   ```

   Pass `--store "$store_id"` as one quoted argument on every command. Read and
   write change artifacts under `<store root>/openspec/changes/<change>/`.
   The base has no `openspec/` root, and you must never run `openspec init` in
   the base or add a `store:` line to a local config.

## Where artifacts live

| Path | Contents |
| --- | --- |
| `<store root>/openspec/changes/<change>/proposal.md` | What the change does and why |
| `<store root>/openspec/changes/<change>/specs/<capability>/spec.md` | Delta spec for each capability |
| `<store root>/openspec/changes/<change>/design.md` | Approach, when the change is architectural or cross-cutting |
| `<store root>/openspec/changes/<change>/tasks.md` | Ordered tasks, each with its failing test and verification command |
| `<store root>/openspec/specs/` | Living specs, updated when a change is archived |
| `.devcontainer/drafting.example.json` | Tracked placeholder example for the drafting config |
| `.devcontainer/drafting.json` | Untracked mode 600 drafting config; never committed |

The helper does not wrap the OpenSpec commands. It only resolves the roots and
the store ID, so every command keeps its normal OpenSpec behavior.

## Verify

Run these inside the container:

```bash
test ! -d openspec
drafting check
store_id="$(drafting path --store)"
openspec validate <change> --strict --store "$store_id"
```

The migration is complete when `test ! -d openspec` passes, `drafting check`
reports no `FAIL` line, and each base change validates through the store.

## Rollback

Revert the commit that deleted the base `openspec/` root:

```bash
git log --oneline -- openspec   # find the deletion commit
git revert <deletion-commit>
```

The revert restores `openspec/config.yaml`, `openspec/changes/`, and
`openspec/specs/`, and returns the control plane to the base-root model. Rebuild
the container if the deletion commit also changed `.devcontainer/`.

The drafting store is separate: the revert does not modify or delete it. Keep
`.devcontainer/drafting.json` if you plan to retry, and do not commit it.
