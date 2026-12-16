{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.sshCa;

  installUserCa = pkgs.writeShellApplication {
    name = "fleet-ca-install-user-ca";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      set -euo pipefail
      pub_src="''${1:?usage: fleet-ca-install-user-ca <ca_user_key.pub>}"
      mkdir -p /etc/ssh/sshd_config.d
      install -m 0644 "$pub_src" "${cfg.userCaPubPath}"
      printf 'TrustedUserCAKeys %s\n' "${cfg.userCaPubPath}" > /etc/ssh/sshd_config.d/10-user-ca.conf
      chmod 0644 /etc/ssh/sshd_config.d/10-user-ca.conf
      systemctl reload-or-restart sshd.service
    '';
  };

  installHostCert = pkgs.writeShellApplication {
    name = "fleet-ca-install-host-cert";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      set -euo pipefail
      cert_src="''${1:?usage: fleet-ca-install-host-cert <host-cert.pub>}"
      mkdir -p /etc/ssh/sshd_config.d
      install -m 0644 "$cert_src" "${cfg.hostCertPath}"
      printf 'HostCertificate %s\n' "${cfg.hostCertPath}" > /etc/ssh/sshd_config.d/20-host-cert.conf
      chmod 0644 /etc/ssh/sshd_config.d/20-host-cert.conf
      systemctl reload-or-restart sshd.service
    '';
  };

  installHostCa = pkgs.writeShellApplication {
    name = "fleet-ca-install-host-ca";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -euo pipefail
      pub_src="''${1:?usage: fleet-ca-install-host-ca <ca_host_key.pub>}"
      install -m 0644 "$pub_src" "${cfg.hostCaPubPath}"
      printf '@cert-authority * %s\n' "$(cat "$pub_src")" > /etc/ssh/fleet_known_hosts
      chmod 0644 /etc/ssh/fleet_known_hosts
    '';
  };

  caInit = pkgs.writeShellApplication {
    name = "fleet-ca-init";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
    ];
    text = ''
      set -euo pipefail
      mkdir -p "${cfg.caDir}"
      chmod 0700 "${cfg.caDir}"
      rm -f "${cfg.caDir}/user_ca" "${cfg.caDir}/user_ca.pub" \
            "${cfg.caDir}/host_ca" "${cfg.caDir}/host_ca.pub" \
            "${cfg.caDir}/rotator_key" "${cfg.caDir}/rotator_key.pub" "${cfg.caDir}/rotator_key-cert.pub"
      ssh-keygen -q -t ed25519 -N "" -C "fleet-user-ca" -f "${cfg.caDir}/user_ca"
      ssh-keygen -q -t ed25519 -N "" -C "fleet-host-ca" -f "${cfg.caDir}/host_ca"
      ssh-keygen -q -t ed25519 -N "" -C "fleet-ca-rotator" -f "${cfg.caDir}/rotator_key"
      chmod 0600 "${cfg.caDir}/user_ca" "${cfg.caDir}/host_ca" "${cfg.caDir}/rotator_key"
      echo "Initialized throwaway SSH CA in ${cfg.caDir}"
    '';
  };

  caSignHost = pkgs.writeShellApplication {
    name = "fleet-ca-sign-host";
    runtimeInputs = [ pkgs.openssh ];
    text = ''
      set -euo pipefail
      pubkey="''${1:?usage: fleet-ca-sign-host <pubkey-file> <hostname> [validity]}"
      hostname="''${2:?usage: fleet-ca-sign-host <pubkey-file> <hostname> [validity]}"
      validity="''${3:-+1h}"
      ssh-keygen -q -s "${cfg.caDir}/host_ca" \
        -I "host-''${hostname}" \
        -h \
        -n "''${hostname}" \
        -V "''${validity}" \
        "''${pubkey}"
    '';
  };

  caSignUser = pkgs.writeShellApplication {
    name = "fleet-ca-sign-user";
    runtimeInputs = [ pkgs.openssh ];
    text = ''
      set -euo pipefail
      pubkey="''${1:?usage: fleet-ca-sign-user <pubkey-file> <identity> [principal] [validity]}"
      identity="''${2:?usage: fleet-ca-sign-user <pubkey-file> <identity> [principal] [validity]}"
      principal="''${3:-${cfg.operatorUser}}"
      validity="''${4:-+15m}"
      ssh-keygen -q -s "${cfg.caDir}/user_ca" \
        -I "''${identity}" \
        -n "''${principal}" \
        -V "''${validity}" \
        "''${pubkey}"
    '';
  };

  caRotate = pkgs.writeShellApplication {
    name = "fleet-ca-rotate";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
    ];
    text = ''
      set -euo pipefail
      if [ "$#" -lt 1 ]; then
        echo "usage: fleet-ca-rotate <host1> [host2 ...]" >&2
        exit 1
      fi

      work="$(mktemp -d)"
      trap 'rm -rf "$work"' EXIT

      # Generate replacement user CA keypair
      ssh-keygen -q -t ed25519 -N "" -C "fleet-user-ca-rotated" -f "$work/user_ca.new"

      # Mint a short-lived rotation cert signed by the CURRENT CA to push the new CA pubkey
      cp "${cfg.caDir}/rotator_key" "$work/rotator_key"
      cp "${cfg.caDir}/rotator_key.pub" "$work/rotator_key.pub"
      chmod 0600 "$work/rotator_key"
      ssh-keygen -q -s "${cfg.caDir}/user_ca" \
        -I "ca-rotation" \
        -n "root,${cfg.operatorUser}" \
        -V "+2m" \
        "$work/rotator_key.pub"

      new_pub="$(cat "$work/user_ca.new.pub")"
      for host in "$@"; do
        # shellcheck disable=SC2029
        ssh -n -o BatchMode=yes \
            -o ConnectTimeout=10 \
            -o StrictHostKeyChecking=yes \
            -o UserKnownHostsFile=/etc/ssh/fleet_known_hosts \
            -i "$work/rotator_key" \
            "root@$host" \
            "tmp=\$(mktemp) && printf '%s\n' '$new_pub' > \"\$tmp\" && fleet-ca-install-user-ca \"\$tmp\" && rm -f \"\$tmp\""
      done

      install -m 0600 "$work/user_ca.new" "${cfg.caDir}/user_ca"
      install -m 0644 "$work/user_ca.new.pub" "${cfg.caDir}/user_ca.pub"
      ${installUserCa}/bin/fleet-ca-install-user-ca "${cfg.caDir}/user_ca.pub"
      echo "Rotated user CA and updated TrustedUserCAKeys on: ca $*"
    '';
  };
in
{
  options.fleet.sshCa = {
    enable = lib.mkEnableOption "fleet SSH Certificate Authority pattern";

    role = lib.mkOption {
      type = lib.types.enum [
        "ca"
        "member"
      ];
      default = "member";
      description = "Whether this host acts as the SSH CA or a fleet member.";
    };

    caDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/fleet-ca";
      description = "Runtime directory for throwaway CA keys (never committed to git).";
    };

    userCaPubPath = lib.mkOption {
      type = lib.types.str;
      default = "/etc/ssh/ca_user_key.pub";
      description = "Path to the trusted SSH user CA public key.";
    };

    hostCaPubPath = lib.mkOption {
      type = lib.types.str;
      default = "/etc/ssh/ca_host_key.pub";
      description = "Path to the trusted SSH host CA public key.";
    };

    hostCertPath = lib.mkOption {
      type = lib.types.str;
      default = "/etc/ssh/ssh_host_ed25519_key-cert.pub";
      description = "Path to this host's CA-signed SSH host certificate.";
    };

    operatorUser = lib.mkOption {
      type = lib.types.str;
      default = "operator";
      description = "Unprivileged operator account authenticated exclusively via SSH user certs.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.${cfg.operatorUser} = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [ ];
    };

    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "prohibit-password";
        AuthorizedPrincipalsFile = "/etc/ssh/authorized_principals/%u";
      };
      extraConfig = ''
        Include /etc/ssh/sshd_config.d/*.conf
      '';
    };

    programs.ssh.extraConfig = ''
      GlobalKnownHostsFile /etc/ssh/fleet_known_hosts
    '';

    environment.etc."ssh/authorized_principals/${cfg.operatorUser}" = {
      text = "${cfg.operatorUser}\n";
      mode = "0644";
    };
    environment.etc."ssh/authorized_principals/root" = {
      text = "${cfg.operatorUser}\nroot\n";
      mode = "0644";
    };

    systemd.tmpfiles.rules = [
      "d /etc/ssh/sshd_config.d 0755 root root -"
    ] ++ lib.optionals (cfg.role == "ca") [
      "d ${cfg.caDir} 0700 root root -"
    ];

    environment.systemPackages =
      [
        installUserCa
        installHostCert
        installHostCa
      ]
      ++ lib.optionals (cfg.role == "ca") [
        caInit
        caSignHost
        caSignUser
        caRotate
      ];
  };
}
