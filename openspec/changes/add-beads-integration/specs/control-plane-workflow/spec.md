# Spec Delta

## ADDED Requirements

### Requirement: Consumers run the ledger through the helper

Control-plane agents and skills SHALL run Beads commands through the `beads` helper, SHALL resolve the drafting store through `drafting path`, and SHALL NOT run `bd` in `devcontainer-base`. They SHALL NOT hardcode a drafting store name or path.

#### Scenario: An agent needs ready work
- **WHEN** an agent needs the next unblocked item
- **THEN** it runs `beads ready` and receives the helper output.

#### Scenario: An agent works in the base
- **WHEN** an agent is working in `devcontainer-base`
- **THEN** it does not run `bd` there and reads the ledger only through the helper.

#### Scenario: No hardcoded store
- **WHEN** a consumer needs the store root
- **THEN** it calls `drafting path` and never names a store or path in a tracked file.

### Requirement: Ledger data stays out of public artifacts

Public docs, tests, and configuration SHALL NOT contain `.beads` data, a private repository name, a token, or a credential-bearing URL. The ledger SHALL live only in the user's drafting store.

#### Scenario: Public file scan
- **WHEN** the public smoke suite scans the repository
- **THEN** it finds no `.beads` data, private repository name, token, or credential-bearing URL.

#### Scenario: The store holds the data
- **WHEN** the ledger exists
- **THEN** every `.beads` file and the Dolt database sit under the drafting store, not in this repository.
