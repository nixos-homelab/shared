{
  description = "NixOS Homelab";
  inputs = {
    systems.url = "github:nix-systems/default-linux";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    import-tree.url = "github:denful/import-tree";
    kubenix = {
      url = "github:hall/kubenix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.systems.follows = "systems";
      inputs.import-tree.follows = "import-tree";
    };
    setup-secrets = {
      url = "github:andsens/nixos-setup-secrets";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.docs.follows = "docs";
    };
    k8sss = {
      url = "github:andsens/k8sss";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.docs.follows = "docs";
      inputs.kube-generators.follows = "kube-generators";
    };
    kube-generators.url = "github:farcaller/nix-kube-generators";
    # The contracts of Alloy, Grafana and Loki, for what the components here write into them, and the providers for the checks
    homelab-monitoring = {
      url = "github:nixos-homelab/monitoring";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.setup-secrets.follows = "setup-secrets";
      inputs.kube-generators.follows = "kube-generators";
      inputs.docs.follows = "docs";
      inputs.homelab-shared.follows = "";
      inputs.import-tree.follows = "import-tree";
    };
    # The Gateway API CRDs, which cilium installs and the workload submodule writes resources of
    homelab-networking = {
      url = "github:nixos-homelab/networking";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.setup-secrets.follows = "setup-secrets";
      inputs.kube-generators.follows = "kube-generators";
      inputs.docs.follows = "docs";
      inputs.homelab-shared.follows = "";
      inputs.homelab-monitoring.follows = "homelab-monitoring";
      inputs.import-tree.follows = "import-tree";
    };
    docs = {
      url = "github:andsens/nix-docs";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };
  outputs =
    {
      systems,
      flake-parts,
      nixpkgs,
      ...
    }@inputs:
    flake-parts.lib.mkFlake { inherit inputs; } (
      {
        config,
        self,
        inputs,
        lib,
        ...
      }:
      let
        features = lib.attrValues config.homelab.features;
      in
      {
        imports = [
          ./nix/features.nix
          (inputs.import-tree ./nix/modules)
        ];
        systems = import systems;
        flake = {
          lib = {
            checks = import ./nix/lib/checks.nix { inherit self inputs lib; };
            crd2types = import ./nix/lib/crd2types.nix { inherit lib; };
            features = import ./nix/lib/features.nix { inherit lib; };
            homepage = import ./nix/lib/homepage.nix { inherit self lib; };
            images = import ./nix/lib/images.nix { inherit lib; };
            k8s = import ./nix/lib/k8s.nix { inherit lib; };
            pins = import ./nix/lib/pins.nix { inherit lib; };
            setup-secrets = import ./nix/lib/setup-secrets.nix { inherit lib; };
          };
        };
        perSystem =
          {
            config,
            pkgs,
            system,
            ...
          }:
          let
            # The configuration of a machine with this flake's features, Alloy, Grafana and Loki
            monitored =
              (inputs.nixpkgs.lib.nixosSystem {
                modules = features ++ [
                  inputs.homelab-monitoring.nixosModules.alloy
                  inputs.homelab-monitoring.nixosModules.grafana
                  inputs.homelab-monitoring.nixosModules.loki
                  self.lib.checks.fixture
                  self.lib.checks.certManagerFixture
                  { nixpkgs.hostPlatform = system; }
                  {
                    homelab = {
                      alloy.enable = true;
                      grafana.enable = true;
                      loki.enable = true;
                      homepage.enable = false;
                      k8sss.enable = false;
                    };
                  }
                ];
              }).config;
          in
          {
            # Dead Nix code. Pattern names stay: modules take { config, lib, pkgs, ... } whether they use them or not
            checks.deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
              deadnix --fail --no-lambda-pattern-names ${self}
              touch $out
            '';
            checks.formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
              find ${self} -name '*.nix' -exec nixfmt --check {} +
              touch $out
            '';
            # One lock node per homelab repo
            checks.flake-lock = self.lib.checks.flakeLock {
              inherit pkgs;
              lockFile = ./flake.lock;
            };
            # The follows that flake-edit derives from the lock
            checks.flake-follows = self.lib.checks.flakeFollows {
              inherit pkgs;
              flake = ./flake.nix;
              lockFile = ./flake.lock;
            };
            # The VM tests, under the NixOS test driver (needs KVM): `nix build .#nixosTests.<name>`. They stay out of the
            # checks, so a plain `nix flake check` takes minutes; CI runs both
            # k3s itself on one node
            legacyPackages.nixosTests.k3s = import ./nix/tests/k3s.nix { inherit self pkgs; };
            # That the VM tests evaluate, without building or running them
            checks.nixos-tests = pkgs.writeText "nixos-tests" (
              lib.concatMapStringsSep "\n" (test: builtins.unsafeDiscardOutputDependency test.drvPath) (
                lib.attrValues config.legacyPackages.nixosTests
              )
            );
            # The parsers of this flake's workloads on their examples, through the pinned Alloy and Loki
            checks.logs = inputs.homelab-monitoring.lib.logs.check {
              inherit pkgs;
              modules = features ++ [ self.lib.checks.certManagerFixture ];
            };
            # The LogQL queries of this flake's dashboard panels, through the pinned Loki: k3s' journal on Cluster
            checks.logql = inputs.homelab-monitoring.lib.logs.queries {
              inherit pkgs;
              config = monitored;
              streams = [
                {
                  source = "journal";
                  node = "nas";
                  unit = "k3s.service";
                  program = "k3s";
                  service_name = "k3s";
                }
              ];
            };
            # The dashboards of this flake against the JSON schemas of the Grafana Foundation SDK
            checks.dashboards = inputs.homelab-monitoring.lib.grafana.check {
              inherit pkgs;
              config = monitored;
            };
            # The PromQL of this flake's alert rules through promtool
            checks.promql = inputs.homelab-monitoring.lib.alerts.check {
              inherit pkgs;
              modules = features ++ [
                self.lib.checks.certManagerFixture
                {
                  homelab = {
                    homepage.enable = false;
                    k8sss.enable = false;
                  };
                }
              ];
            };
            # Each workload feature evaluates with k3s and the host modules of the README, and nothing else
            checks.alone = self.lib.checks.alone {
              inherit pkgs;
              features = lib.getAttrs [ "cert-manager" "homepage" "k3s" "k8sss" ] self.nixosModules;
              host = ./nix/host.nix;
              hosts.k8sss = ./nix/hosts/k8sss.nix;
              readme = ./README.md;
            };
            checks.manifests = self.lib.checks.manifests {
              inherit pkgs;
              modules = features ++ [
                inputs.homelab-monitoring.nixosModules.alloy
                self.lib.checks.certManagerFixture
                {
                  # Evaluates the metrics parts of the modules, off with Alloy
                  homelab.alloy.enable = true;
                }
              ];
            };
            # homepage is this flake's own
            checks.without-providers = inputs.homelab-monitoring.lib.providers.check {
              inherit pkgs;
              providers = [
                "alloy"
                "grafana"
                "loki"
                "mimir"
              ];
              modules = features ++ [ self.lib.checks.certManagerFixture ];
            };
            # Two homepage entries declaring one secret fail with a message naming both
            checks.homepage-secrets =
              let
                inherit
                  (inputs.nixpkgs.lib.nixosSystem {
                    modules = [
                      self.nixosModules.homepage
                      self.nixosModules.k3s
                      self.lib.checks.fixture
                      { nixpkgs.hostPlatform = system; }
                      {
                        homelab.homepage = {
                          widgets.first = {
                            enable = true;
                            secrets.shared.data.FIRST = "FIRST";
                          };
                          services.Section.Second = {
                            enable = true;
                            href = "https://second.example.org";
                            secrets.shared.data.SECOND = "SECOND";
                          };
                        };
                      }
                    ];
                  })
                  config
                  ;
                failed = map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
                expected = "homelab.homepage.services.Section.Second and homelab.homepage.widgets.first declare the secret shared; it is one Secret in the namespace homepage, so one entry declares it";
              in
              assert lib.assertMsg (lib.elem expected failed) "Failed assertions: ${builtins.toJSON failed}";
              pkgs.writeText "homepage-secrets" expected;
            packages = {
              container-utils = pkgs.callPackage ./nix/packages/container-utils { };
              # k3s for working on modules, in an unprivileged sandbox: `nix run .#dev-cluster -- start`
              dev-cluster = pkgs.callPackage ./nix/packages/dev-cluster {
                # What a CNI module installs on a node (networking's cilium); manifests carry Gateway API objects, and
                # cert-manager exits without the CRDs
                gatewayCRDs =
                  (inputs.kube-generators.lib { inherit pkgs; }).toYAMLStreamFile
                    (inputs.homelab-networking.lib.crds.pinned pkgs).gatewayAPI.crds;
              };
              lock-images = pkgs.callPackage ./nix/packages/lock-images { };
              lib-docs = inputs.docs.lib.docs.lib {
                inherit pkgs;
                paths.lib = ./nix/lib;
              };
              options-docs = inputs.docs.lib.docs.options {
                inherit pkgs;
                modules = features;
                repoPath = toString self;
                repoLinkPrefix = "https://github.com/nixos-homelab/shared/blob/main";
                prefixGroups = {
                  cert-manager = [ "homelab.cert-manager" ];
                  cluster = [ "homelab.cluster" ];
                  k3s = [ "homelab.k3s" ];
                  k8sss = [ "homelab.k8sss" ];
                  workloads = [
                    "homelab.workloads"
                    "homelab.kubernetes"
                  ];
                  homepage = [ "homelab.homepage" ];
                };
              };
              manual-docs = inputs.docs.lib.mkdocs.manual {
                inherit pkgs;
                rootDoc = ./README.md;
                pathMap = {
                  kubenix = ./nix/modules/workloads/README.md;
                };
              };
            };
          };
      }
    );
}
