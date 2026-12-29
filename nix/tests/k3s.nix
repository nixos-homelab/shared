# k3s on one node with k3s' bundled network (the homelab cluster runs networking's Cilium instead): the k3s module
# on the checks' fixture, booted under the NixOS test driver. What k3s does on its own, without a CNI module: the
# bundled metrics-server, pruning manifests a deploy or a boot no longer has, draining at shutdown, importing images
# once
{
  self,
  pkgs,
}:
self.lib.vm.suite {
  inherit pkgs;
  prelude = [ ./k3s.py ];
  cases = [
    {
      name = "metrics";
      files = [ ../modules/k3s/test-metrics.py ];
    }
    {
      name = "lifecycle";
      files = [ ../modules/k3s/test-lifecycle.py ];
    }
    {
      name = "secrets";
      files = [ ../modules/k3s/test-secrets.py ];
    }
  ];
  name = "k3s";
  nodes.node =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.k3s
        self.lib.vm.bundled
      ];
      setup-secrets = {
        sources.TEST_PASSWORD = self.lib.setup-secrets.kubeSecretSource pkgs {
          description = "Test password";
          namespace = "default";
          name = "setup-secrets-test";
          field = "password";
          generate = "echo generated-$RANDOM$RANDOM";
        };
        destinations = [
          (self.lib.setup-secrets.kubeSecretDestination pkgs {
            logPrefix = "Test Secret";
            namespace = "default";
            name = "setup-secrets-test";
            data.password = "TEST_PASSWORD";
            restart = [ "deployment/restart-test" ];
          })
        ];
      };
      # Manifests the test links in by hand, as a generation that has them would. The name of this one sorts after
      # rolebindings.yaml of k3s (see the test)
      environment.etc."k3s-prune-test/takeover.yaml".text = ''
        apiVersion: v1
        kind: ConfigMap
        metadata: {name: takeover, namespace: default}
        ---
        # One of k3s' own objects (rolebindings.yaml), which a manifest may take over
        apiVersion: rbac.authorization.k8s.io/v1
        kind: ClusterRoleBinding
        metadata: {name: kube-apiserver-kubelet-admin}
        roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:kubelet-api-admin"}
        subjects: [{apiGroup: rbac.authorization.k8s.io, kind: User, name: kube-apiserver}]
      '';
      environment.etc."k3s-prune-test/prune-test-boot.yaml".text = ''
        apiVersion: v1
        kind: ConfigMap
        metadata: {name: prune-test-boot, namespace: default}
      '';
    };
}
