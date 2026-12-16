# Operator Runbook

Each operational procedure below takes 5 commands.

## 1. Add a New Host (`db`)

```bash
# 1. Create the host module (copy hosts/web.nix or hosts/app.nix and set networking.hostName = "db")
cp hosts/web.nix hosts/db.nix && sed -i 's/"web"/"db"/' hosts/db.nix

# 2. Register nixosConfigurations.db in flake.nix, then verify evaluation & CI gate
nix flake check

# 3. Provision the host's SSH trust from ca (install user CA, host CA, and signed host cert)
ssh root@ca "fleet-ca-sign-host /tmp/db_host.pub db +1h"

# 4. Install the user CA, host CA, and host certificate on db
ssh root@db "fleet-ca-install-user-ca /tmp/ca_user_key.pub && fleet-ca-install-host-ca /tmp/ca_host_key.pub && fleet-ca-install-host-cert /tmp/db_host-cert.pub"

# 5. Activate the declarative NixOS configuration and verify zero drift
ssh root@db "nixos-rebuild switch --flake .#db && fleet-drift-check"
```

## 2. Rotate the SSH User CA

```bash
# 1. Run single-command rotation from ca (generates new CA key, pushes TrustedUserCAKeys, reloads sshd)
ssh root@ca "fleet-ca-rotate app web"

# 2. Verify an old operator certificate is now rejected by app
ssh -o BatchMode=yes -i ~/.ssh/op_key operator@app "whoami" || echo "Old cert rejected as expected"

# 3. Sign a fresh short-lived operator certificate (+15m) with the rotated CA
ssh root@ca "fleet-ca-sign-user /tmp/op_key.pub operator-fresh operator +15m"

# 4. Inspect the new certificate validity window and signing CA fingerprint
ssh-keygen -L -f ~/.ssh/op_key-cert.pub

# 5. Confirm access is restored with the newly signed certificate
ssh -o BatchMode=yes -i ~/.ssh/op_key operator@app "whoami && hostname"
```

## 3. Restore a Host Backup into a Fresh VM

```bash
# 1. Export a snapshot from the source host (data + SSH host key + public age recipient; no deploy/CA keys)
ssh root@app "fleet-backup-export root@ca /var/tmp/app-snapshot.tar.gz /tmp/backup_key"

# 2. Inspect the snapshot manifest to verify contents and confirm no private deploy/CA keys are present
ssh root@ca "tar -tzf /var/tmp/app-snapshot.tar.gz"

# 3. Restore the snapshot into the fresh replacement VM over SSH
ssh root@restore "fleet-backup-restore root@ca /var/tmp/app-snapshot.tar.gz /tmp/backup_key"

# 4. Verify restored application data and public age recipient on the replacement VM
ssh root@restore "ls -la /var/lib/fleet-app/data /var/lib/sops-nix/age-recipient.txt"

# 5. Re-issue a host certificate for the replacement VM and verify drift is clean
ssh root@ca "fleet-ca-sign-host /tmp/restore_host.pub restore +1h"
```
