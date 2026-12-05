# Spec Delta

## ADDED Requirements

### Requirement: Consumers resolve the drafting root through the capability

Control-plane agents and skills SHALL obtain the drafting root through `drafting path` and SHALL NOT hardcode a private repository name or path. When the fallback is active, they SHALL surface the local-only warning.

#### Scenario: An agent needs the drafting documents
- **WHEN** an agent needs the drafting docs, specs, issues, or ledger
- **THEN** it resolves the path with `drafting path` and its subpath flags.

#### Scenario: The fallback is active
- **WHEN** no drafting repository is configured and an agent needs the root
- **THEN** the agent reports that the root is local-only, unbacked, and unsynced.

### Requirement: Private drafting content stays out of public artifacts

Public docs, tests, and configuration SHALL NOT contain a user's private drafting repository name, a token, or a credential-bearing URL. A private consumer SHALL link to the public specification; the public specification SHALL NOT link back to a private repository.

#### Scenario: Public file scan
- **WHEN** the public smoke suite scans the drafting docs and examples
- **THEN** it finds no private repository name, token, or credential-bearing URL.

#### Scenario: Private consumer links outward
- **WHEN** a private issue adopts the capability
- **THEN** it links to the public specification by its public URL.

### Requirement: Privacy scan uses an out-of-band private name

The public privacy test SHALL scan for a synthetic fixture name, token shapes, credential-bearing URLs, private-key headers (`BEGIN ... PRIVATE KEY`), cloud key IDs (`AKIA`), and the repository's existing secret-scanner patterns. It SHALL accept the real private name only from an untracked mode-600 file or an environment variable, and SHALL NOT embed it in a tracked test or public file. It SHALL NOT print it to stdout, stderr, or CI diagnostics.

#### Scenario: Real name is supplied out of band
- **WHEN** the privacy scan runs with the real name from an untracked mode-600 file or environment variable
- **THEN** the scan checks for it without writing it to a tracked file, stdout, stderr, or CI diagnostics.

#### Scenario: Real name is not supplied
- **WHEN** no out-of-band real name is available
- **THEN** the scan checks the synthetic fixture, token and key shapes, credential URLs, and the existing scanner patterns, and reports the real-name check as skipped.

#### Scenario: Test source contains the real name
- **WHEN** a tracked test file contains the real private name
- **THEN** the privacy scan fails.

### Requirement: Drafting changes route through the store

Control-plane changes SHALL use the base repository's own `openspec/` root. Drafting changes SHALL pass `--store <id>` to `openspec new change`, `openspec status`, `openspec validate`, and `openspec archive`, and SHALL obtain the ID from `drafting path --store`. The helper SHALL expose the ID and SHALL NOT wrap the OpenSpec commands.

#### Scenario: A change belongs to the drafting store
- **WHEN** a change edits drafting specs or changes
- **THEN** every OpenSpec command for it carries `--store <id>`.

#### Scenario: A change belongs to the control plane
- **WHEN** a change modifies `devcontainer-base`
- **THEN** its OpenSpec commands use the local root and no `--store` flag.

#### Scenario: The store ID comes from the helper
- **WHEN** an agent needs the store ID
- **THEN** it reads `drafting path --store` and passes that value.

### Requirement: The base stays store-optional

`devcontainer-base` SHALL keep its control-plane specs in its own `openspec/` root. It SHALL NOT add a `store:` line to `openspec/config.yaml`, SHALL NOT move those specs into a drafting store, and SHALL NOT require a `references` entry; `references: [<id>]` remains optional.

#### Scenario: No store line in the base
- **WHEN** the base `openspec/config.yaml` is read
- **THEN** it carries no `store:` line and its specs stay in the base root.

#### Scenario: References stay optional
- **WHEN** the base config has no `references` entry
- **THEN** drafting changes still route with `--store`.
