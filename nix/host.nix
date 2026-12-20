{ inputs, ... }:
{
  imports = [
    inputs.homelab-shared.nixosModules.k3s
    inputs.homelab-shared.nixosModules.cert-manager
  ];
  homelab.k3s.dataDir = "/var/lib/rancher/k3s";
  homelab.workloads = {
    domain = "example.org";
    acmeProvider = "letsencrypt-production";
    gatewayClassName = "cilium";
  };
  homelab.cert-manager =
    let
      webhook-config = {
        provider = "cloudflare";
        secretName = "dns-credentials";
      };
    in
    {
      acme-staging-issuer = { inherit webhook-config; };
      acme-production-issuer = { inherit webhook-config; };
    };
  users.users.admin = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN+kj02ez01d/NBAbS3ybonaf76LMymdbEblV9pHEwZj admin@example.org"
    ];
  };
}
