# ADR 0005: Rollback by NixOS Generation

## Status
Accepted

## Context
Imperative rollbacks (re-running playbooks in reverse or downgrading packages manually) are error-prone and often fail when the network or package repository is degraded during an outage.

## Decision
Rely on atomic NixOS system generations (`/nix/var/nix/profiles/system-*-link`) for rollback:
- Every deployment creates a numbered generation pointing to an immutable `/nix/store/...-nixos-system-*` closure.
- If generation \(N+1\) fails (e.g., a broken `ExecStart` leaving `fleet-app.service` in `failed` state), operators revert immediately with `nixos-rebuild switch --rollback` (using `--no-reexec` when offline).
- `nixos-rebuild list-generations` provides an auditable record of which generation is active.

## Consequences
- Rollbacks are local, fast, and require no network access or Nix evaluation.
- State schema changes in `/var/lib` are not rolled back automatically by NixOS generations; stateful migrations must remain backward-compatible across adjacent generations.
