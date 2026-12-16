{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.drift;

  driftCheck = pkgs.writeShellApplication {
    name = "fleet-drift-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.findutils
      pkgs.nix
    ];
    text = ''
      set -euo pipefail
      status=0

      declared_dir="/run/current-system/etc/systemd/network"
      live_dir="/etc/systemd/network"

      echo "==> Checking /etc/systemd/network against declared system closure..."
      if [ ! -d "$declared_dir" ]; then
        echo "DRIFT: declared directory $declared_dir is missing"
        status=1
      elif [ ! -d "$live_dir" ]; then
        echo "DRIFT: live directory $live_dir is missing"
        status=1
      else
        if ! diff_out="$(diff -ruN "$declared_dir" "$live_dir" 2>&1)"; then
          echo "DRIFT DETECTED in /etc/systemd/network:"
          echo "$diff_out"
          status=1
        fi

        # Also catch hand-replaced symlinks whose content happens to match or extra files
        while IFS= read -r -d "" f; do
          rel="''${f#"$live_dir"/}"
          if [ ! -e "$declared_dir/$rel" ]; then
            echo "DRIFT DETECTED: unmanaged file in live /etc/systemd/network: $rel"
            status=1
          elif [ ! -L "$f" ]; then
            echo "DRIFT DETECTED: $f was hand-modified (no longer a symlink into /etc/static)"
            status=1
          fi
        done < <(find "$live_dir" -mindepth 1 -maxdepth 1 -print0)
      fi

      echo "==> Checking booted vs current system closure via nix store diff-closures..."
      if [ -e /run/booted-system ] && [ -e /run/current-system ]; then
        closure_diff="$(nix --extra-experimental-features nix-command store diff-closures /run/booted-system /run/current-system 2>/dev/null || true)"
        if [ -n "$closure_diff" ]; then
          echo "CLOSURE DIFF (/run/booted-system -> /run/current-system):"
          echo "$closure_diff"
        else
          echo "Closure diff: none (booted == current)"
        fi
      fi

      if [ "$status" -ne 0 ]; then
        echo "RESULT: DRIFT DETECTED (exiting non-zero)"
        exit 1
      fi
      echo "RESULT: NO DRIFT (live host matches declared NixOS closure)"
    '';
  };
in
{
  options.fleet.drift = {
    enable = lib.mkEnableOption "declarative systemd-networkd drift detection and reconciliation";

    managedInterface = lib.mkOption {
      type = lib.types.str;
      default = "fleet0";
      description = "Declaratively managed dummy interface used to demonstrate systemd-networkd drift.";
    };

    managedAddress = lib.mkOption {
      type = lib.types.str;
      default = "10.99.0.2/24";
      description = "Declarative IPv4 address assigned to the managed interface.";
    };
  };

  config = lib.mkIf cfg.enable {
    networking.useNetworkd = lib.mkDefault true;
    systemd.network = {
      enable = true;
      netdevs."10-${cfg.managedInterface}" = {
        netdevConfig = {
          Kind = "dummy";
          Name = cfg.managedInterface;
        };
      };
      networks."20-${cfg.managedInterface}" = {
        matchConfig.Name = cfg.managedInterface;
        address = [ cfg.managedAddress ];
        networkConfig = {
          ConfigureWithoutCarrier = true;
        };
      };
    };

    # Ensure nixos-rebuild switch / switch-to-configuration restores declarative
    # /etc/systemd/network state even if an operator hand-edited or dropped files there.
    system.activationScripts.fleetNetworkdReconcile = lib.stringAfter [ "etc" ] ''
      if [ -d /etc/systemd/network ] && [ -d /etc/static/systemd/network ]; then
        for f in /etc/systemd/network/*; do
          [ -e "$f" ] || [ -L "$f" ] || continue
          base="$(basename "$f")"
          if [ ! -e "/etc/static/systemd/network/$base" ]; then
            rm -rf "$f"
          elif [ ! -L "$f" ]; then
            rm -f "$f"
            ln -s "/etc/static/systemd/network/$base" "$f"
          fi
        done
        for f in /etc/static/systemd/network/*; do
          [ -e "$f" ] || continue
          base="$(basename "$f")"
          if [ ! -L "/etc/systemd/network/$base" ]; then
            rm -rf "/etc/systemd/network/$base"
            ln -s "/etc/static/systemd/network/$base" "/etc/systemd/network/$base"
          fi
        done
      fi
    '';

    environment.systemPackages = [ driftCheck ];
  };
}
