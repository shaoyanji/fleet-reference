# fleet-reference

[![CI Gate](https://github.com/shaoyanji/fleet-reference/actions/workflows/ci.yml/badge.svg)](https://github.com/shaoyanji/fleet-reference/actions/workflows/ci.yml)

A self-contained, reproducible NixOS fleet reference pattern you can boot and verify with one command: declarative hosts (`ca`, `app`, `web`), an OpenSSH Certificate Authority, per-host `sops-nix` secrets, live configuration drift detection, a CI evaluation gate, atomic generation rollback, and SSH backup/restore.

No keys, secrets, or real infrastructure identifiers exist in this repository. All throwaway CAs, SSH host keys, and age keys are generated inside the ephemeral QEMU VMs at runtime.

![fleet-reference demo transcript](assets/demo.gif)

## Quickstart

Requires Linux with Nix flakes enabled (uses `/dev/kvm` automatically when present, falling back to QEMU TCG otherwise).

```bash
# Run the full 4-VM NixOS integration test + secret scan + host evaluations
nix flake check

# Boot the VMs headlessly and print the 7-check transcript
nix run .#demo

# Run the same CI gate locally (secret scan, nix flake check, dry-activate/dry-build)
nix run .#ci-gate
```

## Claims Mapped to Automated Checks

Every operational claim below is executed and asserted by `tests/fleet-demo.nix` (run by both `nix flake check` and `nix run .#demo`):

| # | Operational Claim | Verified Check & Pass Condition | Module |
| --- | --- | --- | --- |
| 1 | Short-lived SSH host & user certificates replace static `authorized_keys` | `ca` issues a `+1h` host cert to `app` and a `+15m` operator cert; `app` accepts the CA-signed key and rejects an unsigned key (`Permission denied`). `[1/7] ... PASS` | `modules/ssh-ca.nix` |
| 2 | Single-command CA rotation invalidates previously issued operator certs | `fleet-ca-rotate` rotates the user CA and updates `TrustedUserCAKeys` across the fleet in one command; the old operator cert is rejected on `app`. `[2/7] ... PASS` | `modules/ssh-ca.nix` |
| 3 | Per-host `sops-nix` secrets decrypt at boot from a host-only age key | `app` decrypts `/run/secrets/app_db_password` at boot with mode `0600`; `web` has no secret file and fails to decrypt `app`'s ciphertext. `[3/7] ... PASS` | `modules/sops.nix` |
| 4 | Running hosts are treated as untrusted; hand-edited network config is caught and reverted | Modifying `/etc/systemd/network/` by hand on `web` causes `fleet-drift-check` to exit non-zero with a diff; `switch` restores declared state and re-passes with zero drift. `[4/7] ... PASS` | `modules/drift.nix` |
| 5 | CI applies the same evaluation and dry-activation gate before deploy | `fleet-dry-activate-check` (`switch-to-configuration dry-activate`) succeeds on `ca`, `app`, and `web`, matching `.github/workflows/ci.yml` and `nix run .#ci-gate`. `[5/7] ... PASS` | `modules/ci.nix` |
| 6 | Broken deployments roll back cleanly by NixOS generation | Activating broken generation 2 (bad `ExecStart`) leaves `fleet-app.service` failed; `nixos-rebuild switch --rollback` restores healthy generation 1 and confirms it via `nixos-rebuild list-generations`. `[6/7] ... PASS` | `hosts/app.nix` |
| 7 | Backups export data, host identity, and age recipient (never private deploy keys) over SSH | `fleet-backup-export` ships a tarball from `app` to `ca` (refusing private deploy/CA keys); `fleet-backup-restore` restores it into a fresh `restore` VM and verifies data, SSH host key, and age recipient. `[7/7] ... PASS` | `modules/backup.nix` |

## Repository Layout

- `flake.nix` — Single flake exporting `nixosConfigurations.{ca,app,web}`, `apps.{demo,ci-gate}`, and `checks`.
- `hosts/{common,ca,app,web}.nix` — Declarative NixOS host definitions.
- `modules/{ssh-ca,sops,drift,backup,ci}.nix` — Reusable NixOS modules implementing the fleet pattern.
- `tests/fleet-demo.nix` — Headless NixOS VM test exercising all 7 checks across 4 VMs (`ca`, `app`, `web`, `restore`).
- `scripts/demo.sh` — Entrypoint for `nix run .#demo` (detects KVM/TCG and invokes the NixOS test driver headlessly).
- `.github/workflows/ci.yml` — GitHub Actions workflow running secret checks, `nix flake check`, `dry-build`, and uploading the live demo transcript artifact.

## Documentation

- [Architecture](docs/architecture.md) — Fleet topology, module boundaries, and Mermaid sequence/state diagrams.
- [Threat Model](docs/threat-model.md) — What the SSH CA and per-host secret controls protect against, and what they do not (including a compromised CA key).
- [Operator Runbook](docs/runbook.md) — 5-command procedures for adding a host, rotating the CA, and restoring a backup.
- Architecture Decision Records:
  - [ADR 0001: SSH CA over key distribution](docs/decisions/0001-ssh-ca-over-key-distribution.md)
  - [ADR 0002: Short-lived certificates](docs/decisions/0002-short-lived-certificates.md)
  - [ADR 0003: Per-host encrypted secrets](docs/decisions/0003-per-host-encrypted-secrets.md)
  - [ADR 0004: Drift check as a first-class CI gate](docs/decisions/0004-drift-check-as-ci-gate.md)
  - [ADR 0005: Rollback by generation](docs/decisions/0005-rollback-by-generation.md)
