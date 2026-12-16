# Threat Model

This document states plainly what the `fleet-reference` operational pattern protects against and what it does **not** protect against.

## Trust Assumptions

- The Nix evaluation and build pipeline (developer workstation or CI runner) is trusted to evaluate the flake honestly.
- The `ca` host's private keys (`/var/lib/fleet-ca/user_ca` and `/var/lib/fleet-ca/host_ca`) are trusted while uncompromised.
- Each host's local age private key (`/var/lib/sops-nix/key.txt`) is trusted to remain on that host only.

## What This Pattern Protects Against

1. **Stale or leaked long-lived operator SSH keys**
   - Member hosts have empty `authorized_keys` files and reject unsigned public keys.
   - Operator certificates expire automatically (15 minutes in the demo) and can be invalidated fleet-wide in one command (`fleet-ca-rotate`) by replacing `TrustedUserCAKeys`.
2. **Host impersonation / TOFU (Trust On First Use) MITM**
   - Clients verify servers via `@cert-authority` in `/etc/ssh/fleet_known_hosts` against short-lived host certificates (`+1h`) rather than blindly accepting unknown host keys.
3. **Cross-host secret lateral movement**
   - `sops-nix` secrets are encrypted per host to that host's dedicated age key (`sops.age.sshKeyPaths = []`). Copying `app`'s encrypted `secrets.yaml` to `web` yields nothing because `web` does not possess `app`'s age private key.
4. **Silent configuration drift on live hosts**
   - Running hosts are treated as untrusted. `fleet-drift-check` diffs live `/etc/systemd/network` against the immutable Nix store closure (`/run/current-system/etc/systemd/network`) and runs `nix store diff-closures`, exiting non-zero when hand edits or rogue files are present.
5. **Broken deployments causing prolonged outages**
   - Every system activation is an atomic NixOS generation. A broken `ExecStart` or unit failure is reversed with `nixos-rebuild switch --rollback` without network access or re-evaluation.
6. **Deploy/CA key leakage into backups**
   - `fleet-backup-export` and `fleet-backup-restore` refuse to archive or unpack private deploy keys, CA private keys, or host age private keys; only data, SSH host identity, and the public age recipient are included.

## What This Pattern Does NOT Protect Against

Say this plainly: **no single control here is magic.**

1. **A compromised CA private key (`user_ca` or `host_ca`)**
   - If an attacker steals `/var/lib/fleet-ca/user_ca`, they can mint valid certificates for any principal (including `root` and `operator`) on every host that trusts that CA until `TrustedUserCAKeys` is rotated out-of-band.
   - If an attacker steals `/var/lib/fleet-ca/host_ca`, they can impersonate any fleet host to clients trusting `@cert-authority`.
   - Mitigation in production: keep the CA private key on an HSM/YubiKey or isolated signing service with short-lived issuance, audit logging, and an out-of-band break-glass rotation procedure.
2. **Root compromise on a live target host**
   - An attacker with root on `app` can read `/run/secrets/app_db_password` and `/var/lib/sops-nix/key.txt`, tamper with running processes in memory, or spoof local drift checks if `fleet-drift-check` is only run locally.
   - Mitigation: run drift checks from an external controller over SSH and re-provision compromised hosts from scratch.
3. **Compromised Git repository, Nix flake inputs, or CI runner**
   - Declarative NixOS faithfully deploys whatever the flake evaluates. A malicious commit merged into `main` or a compromised binary cache will be deployed cleanly.
   - Mitigation: signed commits, branch protection, pinned `flake.lock` hashes, and trusted binary cache signing keys.
4. **Malicious changes outside watched mutable paths**
   - `fleet-drift-check` in this reference checks `/etc/systemd/network` and closure diffs; mutable state under `/var/lib` or unmonitored `/etc` paths requires host-specific integrity rules or impermanence (tmpfs root) for full coverage.
