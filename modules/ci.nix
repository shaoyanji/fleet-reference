{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.ci;

  dryActivateCheck = pkgs.writeShellApplication {
    name = "fleet-dry-activate-check";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -euo pipefail
      if [ ! -x /run/current-system/bin/switch-to-configuration ]; then
        echo "ERROR: /run/current-system/bin/switch-to-configuration not found" >&2
        exit 1
      fi
      /run/current-system/bin/switch-to-configuration dry-activate
    '';
  };
in
{
  options.fleet.ci = {
    enable = lib.mkEnableOption "fleet CI dry-activate and evaluation check helpers";
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ dryActivateCheck ];
  };
}
