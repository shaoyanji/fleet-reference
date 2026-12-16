# ADR 0003: Per-Host Encrypted Secrets with `sops-nix`

## Status
Accepted

## Context
Sharing a single fleet-wide decryption key or baking plaintext secrets into the Nix store (`/nix/store` is world-readable) allows any compromised host or local user to read every service's credentials.

## Decision
Use `sops-nix` (`modules/sops.nix`) with per-host age keys:
- Each host that needs secrets holds its own `0600` age private key at `/var/lib/sops-nix/key.txt`, generated on-host and never committed to Git.
- `sops.age.sshKeyPaths = []` disables implicit fallback to SSH host keys so SSH identity and secret decryption remain decoupled.
- Secrets are decrypted at boot into `/run/secrets/<name>` (tmpfs) with mode `0600`.
- Hosts without secrets (`web`) do not receive the age key and cannot decrypt another host's SOPS ciphertext.

## Consequences
- Compromise of `web` does not expose `app`'s secrets, even if `web` obtains `app`'s encrypted YAML file.
- Secrets never appear in `/nix/store` or in Git history.
- Backing up a host exports only its public age recipient, not its private deploy keys; re-keying a replacement host is explicit.
