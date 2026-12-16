{
  config,
  lib,
  pkgs,
  sops-nix,
  ...
}:
let
  cfg = config.fleet.sops;

  provisionSecret = pkgs.writeShellApplication {
    name = "fleet-sops-provision";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.sops
    ];
    text = ''
      set -euo pipefail
      secret_value="''${1:-fleet-demo-secret-value}"
      key_dir="$(dirname "${cfg.ageKeyFile}")"
      mkdir -p "$key_dir"
      chmod 0700 "$key_dir"

      if [ ! -f "${cfg.ageKeyFile}" ]; then
        age-keygen -o "${cfg.ageKeyFile}" >/dev/null 2>&1
        chmod 0600 "${cfg.ageKeyFile}"
      fi

      recipient="$(age-keygen -y "${cfg.ageKeyFile}")"
      printf '%s\n' "$recipient" > "$key_dir/age-recipient.txt"
      chmod 0644 "$key_dir/age-recipient.txt"

      tmp_plain="$(mktemp --suffix=.yaml)"
      trap 'rm -f "$tmp_plain"' EXIT
      printf '%s: %s\n' "${cfg.secretName}" "$secret_value" > "$tmp_plain"

      sops --encrypt --age "$recipient" --input-type yaml --output-type yaml "$tmp_plain" > "${cfg.sopsFile}"
      chmod 0644 "${cfg.sopsFile}"
      echo "Provisioned per-host sops secret for recipient: $recipient"
    '';
  };
in
{
  imports = [ sops-nix.nixosModules.sops ];

  options.fleet.sops = {
    enable = lib.mkEnableOption "per-host sops-nix secret decryption from host-only age key";

    ageKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sops-nix/key.txt";
      description = "Path to the host-local age private key (generated at runtime, never committed).";
    };

    sopsFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sops-nix/secrets.yaml";
      description = "Path to the sops-encrypted YAML file for this host.";
    };

    secretName = lib.mkOption {
      type = lib.types.str;
      default = "app_db_password";
      description = "Name of the decrypted secret materialized under /run/secrets/.";
    };
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = [
        pkgs.age
        pkgs.sops
      ];
    }
    (lib.mkIf cfg.enable {
      sops = {
        validateSopsFiles = false;
        defaultSopsFile = cfg.sopsFile;
        age = {
          keyFile = cfg.ageKeyFile;
          sshKeyPaths = [ ];
        };
        gnupg.sshKeyPaths = [ ];
        secrets.${cfg.secretName} = {
          mode = "0600";
          owner = "root";
          group = "root";
        };
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/sops-nix 0700 root root -"
      ];

      environment.systemPackages = [ provisionSecret ];
    })
  ];
}
