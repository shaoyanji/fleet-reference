# Architecture

`fleet-reference` models a small declarative NixOS fleet (`ca`, `app`, `web`) built from a single flake (`flake.nix`) and five composable NixOS modules (`modules/{ssh-ca,sops,drift,backup,ci}.nix`).

## Fleet Topology & Trust Boundaries

```mermaid
flowchart TB
    subgraph Repo["Git Repository (Single Flake)"]
        Flake["flake.nix\nnixosConfigurations.{ca,app,web}"]
        Mods["modules/\nssh-ca · sops · drift · backup · ci"]
        Tests["tests/fleet-demo.nix\nHeadless NixOS VM Test"]
        Flake --> Mods
        Flake --> Tests
    end

    subgraph CI["CI Gate (GitHub Actions / Local)"]
        SecCheck["Secret Scan\n(no committed keys)"]
        FlakeCheck["nix flake check\n(4-VM integration test)"]
        DryAct["dry-activate / dry-build\nca · app · web"]
        SecCheck --> FlakeCheck --> DryAct
    end

    Repo --> CI

    subgraph Fleet["Runtime Fleet (QEMU VMs in Demo)"]
        CA["ca\nSSH User CA + Host CA\nfleet-ca-{init,sign-host,sign-user,rotate}"]
        APP["app\nfleet-app.service\nper-host sops-nix secret (0600)\ngeneration rollback"]
        WEB["web\nsystemd-networkd (fleet0)\nfleet-drift-check"]
        RST["restore (fresh VM)\nfleet-backup-restore"]

        CA -- "1. Short-lived host certs (+1h)\n& TrustedUserCAKeys" --> APP
        CA -- "1. Short-lived host certs (+1h)\n& TrustedUserCAKeys" --> WEB
        CA -- "2. Single-command CA rotation\n(fleet-ca-rotate)" --> APP
        CA -- "2. Single-command CA rotation" --> WEB
        APP -- "7. Backup tarball over SSH\n(data + host key + age recipient)" --> CA
        CA -- "7. Restore tarball over SSH" --> RST
    end
```

## Module Responsibilities

| Module | Path | Role |
| --- | --- | --- |
| SSH CA | `modules/ssh-ca.nix` | Configures `sshd` with `TrustedUserCAKeys`, `AuthorizedPrincipalsFile`, `HostCertificate`, and `@cert-authority` host verification. Provides `fleet-ca-{init,sign-host,sign-user,rotate}` on `ca`. |
| Per-host Secrets | `modules/sops.nix` | Integrates `sops-nix` with a host-local age private key (`/var/lib/sops-nix/key.txt`, mode `0600`). Decrypts `/run/secrets/app_db_password` at boot with mode `0600` on `app` only; SSH-key fallback is disabled. |
| Drift Detection | `modules/drift.nix` | Declares `systemd-networkd` units (`10-fleet0.netdev`, `20-fleet0.network`), installs `fleet-drift-check` (comparing live `/etc/systemd/network` against `/run/current-system/etc/systemd/network` plus `nix store diff-closures`), and reconciles unmanaged drift on `switch`. |
| Backups | `modules/backup.nix` | Provides `fleet-backup-export` and `fleet-backup-restore` over SSH. Snapshots include application data, SSH host keypair, and the public age recipient; private deploy and CA keys are explicitly rejected. |
| CI Gate | `modules/ci.nix` | Provides `fleet-dry-activate-check` (`switch-to-configuration dry-activate`) on NixOS hosts, paired with the `ci-gate` app and `.github/workflows/ci.yml`. |

## SSH Certificate & Rotation Sequence

```mermaid
sequenceDiagram
    participant Op as Operator Key
    participant CA as ca (SSH CA)
    participant App as app (sshd)

    CA->>App: Install TrustedUserCAKeys + HostCertificate (+1h)
    CA->>Op: fleet-ca-sign-user (+15m, principal=operator)
    Op->>App: ssh operator@app (signed cert)
    App-->>Op: Accepted (ED25519-CERT)

    Note over Op,App: Unsigned key attempts login -> Permission denied (publickey)

    CA->>App: fleet-ca-rotate app web (mint +2m rotator cert, push new CA pubkey, reload sshd)
    Op->>App: ssh operator@app (old cert)
    App-->>Op: Rejected (old CA no longer trusted)
```

## Generation Rollback Flow

```mermaid
stateDiagram-v2
    [*] --> Gen1: Generation 1 (healthy fleet-app.service)
    Gen1 --> Gen2: Activate Generation 2 (broken ExecStart)
    Gen2 --> Failed: fleet-app.service enters failed state
    Failed --> Gen1: nixos-rebuild switch --rollback
    Gen1 --> [*]: fleet-app.service active (Gen 1 current)
```
