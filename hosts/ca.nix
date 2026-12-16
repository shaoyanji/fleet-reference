{ ... }:
{
  networking.hostName = "ca";

  fleet = {
    sshCa.role = "ca";
    sops.enable = false;
    drift.enable = false;
  };
}
