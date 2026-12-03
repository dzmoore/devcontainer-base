# Spec Delta

## ADDED Requirements

### Requirement: Drafting repository is not an OpenSpec root by default

A drafting repository SHALL NOT be required to contain an `openspec/` root. The `specs` root SHALL be a configurable convention. The OpenSpec root requirement SHALL apply to the repository under change, not to the drafting store.

#### Scenario: Drafting store has no OpenSpec root
- **WHEN** the drafting repository has no `openspec/` directory
- **THEN** `drafting path --specs` prints the configured conventional path and the absence is only a warning.

#### Scenario: OpenSpec change lives in the control plane
- **WHEN** a change modifies `devcontainer-base`
- **THEN** its OpenSpec artifacts live in the `devcontainer-base` root, not in the drafting repository.
