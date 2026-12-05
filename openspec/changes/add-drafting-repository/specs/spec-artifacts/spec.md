# Spec Delta

## ADDED Requirements

### Requirement: Drafting repository is an OpenSpec store

A drafting repository SHALL contain an `openspec/` root and a committed `.openspec-store/store.yaml` with `version: 1` and the store ID. Its registration SHALL live in the machine-local OpenSpec registry outside the repository and SHALL NEVER be committed. Drafting changes SHALL live under the store's `openspec/changes/`.

#### Scenario: Store metadata is committed
- **WHEN** a drafting store is created
- **THEN** `openspec/config.yaml`, `openspec/specs/.gitkeep`, `openspec/changes/archive/.gitkeep`, and `.openspec-store/store.yaml` are in its repository.

#### Scenario: Registry stays machine-local
- **WHEN** the store is registered on a machine
- **THEN** the registry entry stays in the machine-local OpenSpec registry, outside the repository, and no registry file enters the repository.

#### Scenario: Drafting change lives in the store
- **WHEN** a change modifies the drafting repository
- **THEN** its OpenSpec artifacts live under the store's `openspec/changes/`.

### Requirement: Control-plane repo remains store-optional

`devcontainer-base` SHALL keep its own `openspec/` root for the control-plane specs and SHALL NOT add a `store:` line or move those specs into a drafting store. Drafting changes SHALL be routed with `--store`, and a `references` entry SHALL remain optional.

#### Scenario: Base change stays local
- **WHEN** a change modifies `devcontainer-base`
- **THEN** its OpenSpec artifacts live in the base `openspec/` root.

#### Scenario: Drafting change routes outward
- **WHEN** a change modifies the drafting store
- **THEN** the OpenSpec command for it carries `--store <id>`.
