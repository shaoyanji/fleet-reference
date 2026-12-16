# ADR 0004: Drift Check as a First-Class CI Gate

## Status
Accepted

## Context
Even on NixOS, mutable paths under `/etc` (such as `/etc/systemd/network/`) can be hand-edited by an operator during an incident. If the running machine is assumed to match Git, configuration drift accumulates silently until the next reboot breaks production.

## Decision
Treat every running host as untrusted and make drift checking plus pre-deploy evaluation a first-class gate (`modules/drift.nix`, `modules/ci.nix`, `.github/workflows/ci.yml`):
- `fleet-drift-check` compares live `/etc/systemd/network/` against `/run/current-system/etc/systemd/network/` (catching edited files, replaced symlinks, and unmanaged drop-ins) and runs `nix store diff-closures /run/booted-system /run/current-system`, exiting non-zero on drift.
- An activation reconciliation hook ensures `nixos-rebuild switch` restores declarative `/etc/systemd/network/` state.
- CI runs the same `nix flake check` (including the 4-VM integration test) and `dry-activate` / `dry-build` across `ca`, `app`, and `web` before deployment.

## Consequences
- Hand edits on live hosts are surfaced with a concrete diff and reverted deterministically by `switch`.
- CI catches broken host evaluations, missing modules, and secret leaks before any target machine is touched.
- Operators must express network or service fixes in Nix rather than patching `/etc` in place.
