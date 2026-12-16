{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.backup;

  backupExport = pkgs.writeShellApplication {
    name = "fleet-backup-export";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.gnutar
      pkgs.gzip
      pkgs.openssh
    ];
    text = ''
      set -euo pipefail
      ssh_target="''${1:?usage: fleet-backup-export <user@host> <remote-tarball-path> [ssh-identity-file]}"
      remote_path="''${2:?usage: fleet-backup-export <user@host> <remote-tarball-path> [ssh-identity-file]}"
      ssh_key="''${3:-}"

      stage="$(mktemp -d)"
      trap 'rm -rf "$stage"' EXIT

      mkdir -p "$stage/data" "$stage/ssh" "$stage/age"

      if [ -d "${cfg.dataDir}" ]; then
        cp -a "${cfg.dataDir}/." "$stage/data/"
      fi

      install -m 0600 /etc/ssh/ssh_host_ed25519_key "$stage/ssh/ssh_host_ed25519_key"
      install -m 0644 /etc/ssh/ssh_host_ed25519_key.pub "$stage/ssh/ssh_host_ed25519_key.pub"

      if [ -f "${cfg.ageRecipientFile}" ]; then
        install -m 0644 "${cfg.ageRecipientFile}" "$stage/age/recipient.txt"
      elif [ -f "${cfg.ageKeyFile}" ]; then
        age-keygen -y "${cfg.ageKeyFile}" > "$stage/age/recipient.txt"
        chmod 0644 "$stage/age/recipient.txt"
      else
        echo "ERROR: neither ${cfg.ageRecipientFile} nor ${cfg.ageKeyFile} exists" >&2
        exit 1
      fi

      # Safety check: never include any private deploy key or CA key
      if find "$stage" \( -name 'id_*' -o -name 'user_ca*' -o -name 'host_ca*' -o -name 'key.txt' \) | grep -q .; then
        echo "ERROR: refused to export forbidden private deploy/CA key" >&2
        exit 1
      fi

      ssh_opts=(
        -o BatchMode=yes
        -o StrictHostKeyChecking=yes
        -o UserKnownHostsFile=/etc/ssh/fleet_known_hosts
      )
      if [ -n "$ssh_key" ]; then
        ssh_opts+=(-i "$ssh_key")
      fi

      # shellcheck disable=SC2029
      tar -C "$stage" -czf - . | ssh "''${ssh_opts[@]}" "$ssh_target" "mkdir -p \"\$(dirname '$remote_path')\" && cat > '$remote_path'"
      echo "Exported snapshot (data + SSH host key + age recipient; no private deploy key) to $ssh_target:$remote_path"
    '';
  };

  backupRestore = pkgs.writeShellApplication {
    name = "fleet-backup-restore";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnutar
      pkgs.gzip
      pkgs.openssh
    ];
    text = ''
      set -euo pipefail
      ssh_target="''${1:?usage: fleet-backup-restore <user@host> <remote-tarball-path> [ssh-identity-file]}"
      remote_path="''${2:?usage: fleet-backup-restore <user@host> <remote-tarball-path> [ssh-identity-file]}"
      ssh_key="''${3:-}"

      work="$(mktemp -d)"
      trap 'rm -rf "$work"' EXIT

      ssh_opts=(
        -o BatchMode=yes
        -o StrictHostKeyChecking=yes
        -o UserKnownHostsFile=/etc/ssh/fleet_known_hosts
      )
      if [ -n "$ssh_key" ]; then
        ssh_opts+=(-i "$ssh_key")
      fi

      # shellcheck disable=SC2029
      ssh "''${ssh_opts[@]}" "$ssh_target" "cat '$remote_path'" > "$work/snapshot.tar.gz"

      # Verify archive contains no private deploy/CA keys
      if tar -tzf "$work/snapshot.tar.gz" | grep -E '(^|/)(id_|user_ca|host_ca|key\.txt)' >/dev/null 2>&1; then
        echo "ERROR: archive contains forbidden private deploy/CA key" >&2
        exit 1
      fi

      mkdir -p "$work/extract"
      tar -xzf "$work/snapshot.tar.gz" -C "$work/extract"

      mkdir -p "${cfg.dataDir}" /etc/ssh /var/lib/sops-nix
      cp -a "$work/extract/data/." "${cfg.dataDir}/"
      install -m 0600 "$work/extract/ssh/ssh_host_ed25519_key" /etc/ssh/ssh_host_ed25519_key
      install -m 0644 "$work/extract/ssh/ssh_host_ed25519_key.pub" /etc/ssh/ssh_host_ed25519_key.pub
      install -m 0644 "$work/extract/age/recipient.txt" "${cfg.ageRecipientFile}"

      echo "Restored snapshot into ${cfg.dataDir}, /etc/ssh, and ${cfg.ageRecipientFile}"
    '';
  };
in
{
  options.fleet.backup = {
    enable = lib.mkEnableOption "fleet snapshot export and restore over SSH";

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/fleet-app/data";
      description = "Application data directory included in snapshots.";
    };

    ageKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sops-nix/key.txt";
      description = "Host age key used only to derive the public age recipient if needed.";
    };

    ageRecipientFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sops-nix/age-recipient.txt";
      description = "Public age recipient file exported and restored with snapshots.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      backupExport
      backupRestore
    ];
  };
}
