{
  description = "Reproducible NixOS fleet reference: SSH CA, per-host sops-nix secrets, drift detection, generation rollback, backups, and CI gate";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      sops-nix,
    }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      lib = nixpkgs.lib;

      fleetModules = [
        ./modules/ssh-ca.nix
        ./modules/sops.nix
        ./modules/drift.nix
        ./modules/backup.nix
        ./modules/ci.nix
      ];

      mkHost =
        hostModule:
        lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit sops-nix;
          };
          modules = [
            ./hosts/common.nix
            hostModule
          ] ++ fleetModules;
        };

      fleetDemoTest = import ./tests/fleet-demo.nix {
        inherit
          self
          pkgs
          lib
          sops-nix
          ;
      };

      demoPkg = pkgs.writeShellApplication {
        name = "fleet-reference-demo";
        runtimeInputs = with pkgs; [
          coreutils
          gnugrep
        ];
        text = ''
          export FLEET_DEMO_DRIVER="${fleetDemoTest.driver}/bin/nixos-test-driver"
          exec ${pkgs.bash}/bin/bash ${./scripts/demo.sh} "$@"
        '';
      };

      ciGatePkg = pkgs.writeShellApplication {
        name = "fleet-ci-gate";
        runtimeInputs = with pkgs; [
          coreutils
          git
          gnugrep
          nix
          nixos-rebuild
        ];
        text = ''
          set -euo pipefail
          repo_root="''${1:-$(pwd)}"
          cd "$repo_root"

          echo "==> [CI Gate] Checking repository for committed secrets..."
          secret_pattern='[a]ge1|[B]EGIN .*PRIVATE KEY'
          if git grep -iE "$secret_pattern" >/dev/null 2>&1; then
            echo "FAIL: secret pattern found in git tree:"
            git grep -n -iE "$secret_pattern"
            exit 1
          fi
          echo "PASS: no committed secrets or age recipients found"

          echo "==> [CI Gate] Running nix flake check..."
          nix flake check --print-build-logs

          echo "==> [CI Gate] Running nixos-rebuild dry-activate / dry-build for ca, app, web..."
          for host in ca app web; do
            if [ -f /etc/NIXOS ]; then
              nixos-rebuild dry-activate --flake ".#$host"
            else
              nixos-rebuild dry-build --flake ".#$host"
            fi
          done
          echo "PASS: CI gate succeeded"
        '';
      };

      noSecretsCheck = pkgs.runCommand "check-no-committed-secrets" {
        nativeBuildInputs = [ pkgs.gnugrep ];
      } ''
        pattern='[a]ge1|[B]EGIN .*PRIVATE KEY'
        if grep -rniE "$pattern" ${self}; then
          echo "ERROR: committed secret or age recipient detected in repository!"
          exit 1
        fi
        mkdir -p "$out"
        echo "PASS: no committed secrets found" > "$out/result.txt"
      '';
    in
    {
      nixosModules = {
        ssh-ca = ./modules/ssh-ca.nix;
        sops = ./modules/sops.nix;
        drift = ./modules/drift.nix;
        backup = ./modules/backup.nix;
        ci = ./modules/ci.nix;
      };

      nixosConfigurations = {
        ca = mkHost ./hosts/ca.nix;
        app = mkHost ./hosts/app.nix;
        web = mkHost ./hosts/web.nix;
      };

      packages.${system} = {
        demo = demoPkg;
        ci-gate = ciGatePkg;
        default = demoPkg;
      };

      apps.${system} = {
        demo = {
          type = "app";
          program = "${demoPkg}/bin/fleet-reference-demo";
          meta.description = "Boot the fleet-reference NixOS VMs and run all 7 checks";
        };
        ci-gate = {
          type = "app";
          program = "${ciGatePkg}/bin/fleet-ci-gate";
          meta.description = "Run the fleet-reference CI gate (secret check, flake check, dry-activate)";
        };
        default = {
          type = "app";
          program = "${demoPkg}/bin/fleet-reference-demo";
          meta.description = "Boot the fleet-reference NixOS VMs and run all 7 checks";
        };
      };

      checks.${system} = {
        fleet-demo = fleetDemoTest;
        no-committed-secrets = noSecretsCheck;
        eval-ca = self.nixosConfigurations.ca.config.system.build.toplevel;
        eval-app = self.nixosConfigurations.app.config.system.build.toplevel;
        eval-web = self.nixosConfigurations.web.config.system.build.toplevel;
      };
    };
}
