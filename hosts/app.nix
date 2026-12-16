{ pkgs, ... }:
let
  fleetAppBin = pkgs.writeShellApplication {
    name = "fleet-app";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      mkdir -p /var/lib/fleet-app/data
      echo "healthy" > /var/lib/fleet-app/data/status.txt
      exec sleep infinity
    '';
  };
in
{
  networking.hostName = "app";

  fleet = {
    sshCa.role = "member";
    sops.enable = true;
    drift.enable = false;
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/fleet-app 0755 root root -"
    "d /var/lib/fleet-app/data 0755 root root -"
  ];

  systemd.services.fleet-app = {
    description = "Fleet Reference Application Service";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${fleetAppBin}/bin/fleet-app";
      Restart = "on-failure";
      RestartSec = "1s";
    };
  };
}
