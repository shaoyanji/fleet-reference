{
  lib,
  pkgs,
  ...
}:
{
  system.stateVersion = "26.11";

  # Minimal defaults so standalone nixosConfigurations evaluate and build cleanly
  # while NixOS VM tests override boot/filesystems with their virtualisation profile.
  boot.loader.grub = {
    enable = lib.mkDefault true;
    device = lib.mkDefault "nodev";
  };
  fileSystems."/" = lib.mkDefault {
    device = "/dev/vda";
    fsType = "ext4";
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  documentation.enable = lib.mkDefault false;
  networking.firewall.allowedTCPPorts = [ 22 ];

  fleet = {
    sshCa.enable = true;
    backup.enable = true;
    ci.enable = true;
  };

  environment.systemPackages = with pkgs; [
    coreutils
    gnugrep
    nixos-rebuild
  ];
}
