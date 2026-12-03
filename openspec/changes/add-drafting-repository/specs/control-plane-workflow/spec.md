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
