{ inputs, ... }:
{
  imports = [
    inputs.homelab-shared.nixosModules.k3s
    inputs.homelab-shared.nixosModules.cert-manager
  ];
  homelab.workloads = {
    domain = "example.org";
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
}
