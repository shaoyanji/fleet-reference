{ ... }:
{
  networking.hostName = "web";

  fleet = {
    sshCa.role = "member";
    sops.enable = false;
    drift = {
      enable = true;
      managedInterface = "fleet0";
      managedAddress = "10.99.0.2/24";
    };
  };
}
