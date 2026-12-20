{
  config,
  inputs,
  self,
  ...
}:
let
  inherit (config.homelab.features) cluster;
in
{
  homelab.features.k8sss =
    {
      config,
      options,
      lib,
      pkgs,
      ...
    }:
    let
      # k8sss' own image refs, preloaded from the lock k8sss ships with them: kept here, it went stale whenever a consumer's
      # k8sss input (which follows its own) moved a default
      refs = map (image: image.default) (lib.attrValues options.k8sss.images);
      images = self.lib.images.locked pkgs (inputs.k8sss.lib.imageLock
        or (throw "This k8sss predates its lib.imageLock, update the k8sss input")
      ) refs;
    in
    {
      imports = [
        cluster
        inputs.k8sss.nixosModules.default
        inputs.homelab-monitoring.nixosModules.alloy-contract
        inputs.homelab-monitoring.nixosModules.grafana-contract
      ];
      options.homelab.k8sss = {
        enable = lib.mkEnableOption "k8sss" // {
          default = true;
        };
      };
      config = lib.mkIf config.homelab.k8sss.enable {
        k8sss.enable = true;
        k8sss.images = lib.mapAttrs (
          _: image: lib.mkDefault (images.refFor image.default)
        ) options.k8sss.images;
        homelab.cluster.images = images.images;
        k8sss.dnsNames = [ "${config.networking.hostName}.${config.homelab.workloads.domain}" ];
        # Next to the objects k8sss puts in the manifest k8sss: who may reach step-ca. Policies match the port of the pod
        # (`api`, 9000 in the k8sss module), not the NodePort.
        homelab.kubernetes.submodules.instances.k8sss = lib.mkIf config.k8sss.enable {
          submodule = "manifest";
          config.submodules.instances.k8sss = {
            submodule = "pods";
            args = {
              ports.api = {
                containerPort = 9000;
                from = [ (if config.k8sss.nodePort != null then "all" else "pods") ];
              };
            };
          };
        };
      };
    };
}
