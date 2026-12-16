# ADR 0001: SSH Certificate Authority Over Static Key Distribution

## Status
Accepted

## Context
Distributing static operator public keys into `authorized_keys` across a multi-host fleet creates an \(O(U \times H)\) management problem: adding or revoking an operator requires touching every host, stale keys accumulate, and clients rely on Trust On First Use (TOFU) host key fingerprints.

## Decision
Use an OpenSSH Certificate Authority (`modules/ssh-ca.nix`) with separate user and host CA keypairs:
- Member hosts trust only `TrustedUserCAKeys /etc/ssh/ca_user_key.pub` and authorize principals via `/etc/ssh/authorized_principals/%u` with empty `authorized_keys`.
- Member hosts present CA-signed `HostCertificate` files; clients verify them via `@cert-authority * <host-ca-pubkey>` in `/etc/ssh/fleet_known_hosts`.
- Unsigned keys are rejected by `sshd`.

## Consequences
- Adding a host requires trusting one CA public key, not synchronizing user lists.
- Revoking all existing user certificates is a single-command CA rotation (`fleet-ca-rotate`).
- The CA private key becomes a high-value asset (documented in `docs/threat-model.md`) and must never be committed to Git.
