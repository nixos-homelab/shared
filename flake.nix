{
  description = "NixOS Homelab";
  inputs = {
    systems.url = "github:nix-systems/default-linux";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    flake-parts.url = "github:hercules-ci/flake-parts";
    kubenix = {
      url = "github:hall/kubenix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.systems.follows = "systems";
    };
    setup-secrets = {
      url = "github:andsens/nixos-setup-secrets";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
    k8sss = {
      url = "github:andsens/k8sss";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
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
        flake-parts-lib,
        self,
        inputs,
        lib,
        ...
      }:
      let
        inherit (flake-parts-lib) importApply;
      in
      {
        systems = import systems;
        flake = {
          lib = {
            importsApply = map (path: importApply path { inherit self inputs; });
            checks = import ./nix/lib/checks.nix { inherit self inputs lib; };
            crd2types = import ./nix/lib/crd2types.nix { inherit lib; };
            crds = import ./nix/lib/crds.nix { inherit self inputs lib; };
            features = import ./nix/lib/features.nix { inherit lib; };
            homepage = import ./nix/lib/homepage.nix { inherit lib; };
            images = import ./nix/lib/images.nix { inherit lib; };
            ipv4 = import ./nix/lib/ipv4.nix { inherit lib; };
            k8s = import ./nix/lib/k8s.nix { inherit lib; };
            pins = import ./nix/lib/pins.nix { inherit lib; };
            setup-secrets = import ./nix/lib/setup-secrets.nix { inherit lib; };
          };
          nixosModules = {
            cert-manager = importApply ./nix/modules/cert-manager { inherit self inputs; };
            cluster = importApply ./nix/modules/cluster { inherit self inputs; };
            homepage = importApply ./nix/modules/homepage { inherit self inputs; };
            homepage-contract = importApply ./nix/modules/homepage/contract.nix { inherit self inputs; };
            k3s = importApply ./nix/modules/k3s { inherit self inputs; };
            k8sss = importApply ./nix/modules/k8sss { inherit self inputs; };
            workloads = importApply ./nix/modules/workloads { inherit self inputs; };
          };
        };
        perSystem =
          {
            config,
            pkgs,
            system,
            ...
          }:
          {
            # Dead Nix code. Pattern names stay: modules take { config, lib, pkgs, ... } whether they use them or not
            checks.deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
              deadnix --fail --no-lambda-pattern-names ${self}
              touch $out
            '';
            # One lock node per homelab repo
            checks.flake-lock = self.lib.checks.flakeLock {
              inherit pkgs;
              lockFile = ./flake.lock;
            };
            # The VM tests, under the NixOS test driver (needs KVM): `nix build .#nixosTests.<name>`. They stay out of the
            # checks, so a plain `nix flake check` takes minutes; CI runs both
            # k3s itself on one node
            legacyPackages.nixosTests.k3s = import ./nix/tests/k3s.nix { inherit self pkgs lib; };
            # That the VM tests evaluate, without building or running them
            checks.nixos-tests = pkgs.writeText "nixos-tests" (
              lib.concatMapStringsSep "\n" (test: builtins.unsafeDiscardOutputDependency test.drvPath) (
                lib.attrValues config.legacyPackages.nixosTests
              )
            );
            # The parsers of this flake's workloads on their examples, through the pinned Alloy and Loki
            checks.logs = inputs.homelab-monitoring.lib.logs.check {
              inherit pkgs;
              modules = [
                {
                  homelab = {
                    cert-manager.enable = true;
                    k8sss.enable = true;
                  };
                }
              ];
            };
            # The LogQL queries of this flake's dashboard panels, through the pinned Loki: k3s' journal on Cluster
            checks.logql = inputs.homelab-monitoring.lib.logs.queries {
              inherit pkgs;
              config =
                (inputs.nixpkgs.lib.nixosSystem {
                  modules =
                    lib.attrValues self.nixosModules
                    ++ lib.attrValues inputs.homelab-monitoring.nixosModules
                    ++ [
                      self.lib.checks.fixture
                      { nixpkgs.hostPlatform = system; }
                      {
                        homelab = {
                          alloy.enable = true;
                          cert-manager.enable = true;
                          grafana.enable = true;
                          loki.enable = true;
                        };
                      }
                    ];
                }).config;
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
            # The PromQL of this flake's alert rules through promtool, with Grafana on to have them
            checks.promql = inputs.homelab-monitoring.lib.alerts.check {
              inherit pkgs;
              config =
                (inputs.nixpkgs.lib.nixosSystem {
                  modules =
                    lib.attrValues self.nixosModules
                    ++ lib.attrValues inputs.homelab-monitoring.nixosModules
                    ++ [
                      self.lib.checks.fixture
                      { nixpkgs.hostPlatform = system; }
                      {
                        homelab = {
                          alloy.enable = true;
                          cert-manager.enable = true;
                          grafana.enable = true;
                        };
                      }
                    ];
                }).config;
            };
            checks.manifests = self.lib.checks.manifests {
              inherit pkgs;
              modules = [
                inputs.homelab-monitoring.nixosModules.alloy
                {
                  homelab = {
                    cert-manager.enable = true;
                    homepage.enable = true;
                    k8sss.enable = true;
                    # Evaluates the metrics parts of the modules, off with Alloy
                    alloy.enable = true;
                  };
                }
              ];
            };
            # The workloads of this flake with the contracts of Alloy, Grafana, Loki and Mimir and none of their
            # implementations; homepage is this flake's own, and the PostgreSQL and Redis implementations would be in
            # only where a workload asserts on their presence. The manifests as `manifests` checks them, none of the
            # four present, nothing deployed for Alloy to scrape
            checks.without-providers =
              let
                providers = [
                  "alloy"
                  "grafana"
                  "loki"
                  "mimir"
                ];
                inherit
                  (inputs.nixpkgs.lib.nixosSystem {
                    modules =
                      lib.attrValues self.nixosModules
                      ++ map (p: inputs.homelab-monitoring.nixosModules."${p}-contract") providers
                      ++ [
                        self.lib.checks.fixture
                        { nixpkgs.hostPlatform = system; }
                        {
                          homelab = {
                            cert-manager.enable = true;
                            homepage.enable = true;
                            k8sss.enable = true;
                          };
                        }
                      ];
                  })
                  config
                  ;
                present = lib.filter (p: config.homelab.${p}.present) providers;
              in
              assert lib.assertMsg (present == [ ]) "Present without an implementation: ${toString present}";
              pkgs.runCommand "without-providers"
                {
                  nativeBuildInputs = [ pkgs.yq-go ];
                  manifests = self.lib.checks.manifests {
                    inherit pkgs config;
                    name = "without-providers";
                  };
                }
                ''
                  # The cert-manager release serves its metrics whether or not anything scrapes them
                  scraped=$(yq e -N '(.items[]? // .)
                    | select(.kind == "ServiceMonitor" or .kind == "PodMonitor"
                      or (.kind == "Service" and ([.spec.ports[]? | select(.name // "" | test("metrics"))] | length > 0))
                      or ([.. | select(tag == "!!map") | select(has("image") and (.name | tag == "!!str"))
                        | select(.name | test("exporter"))] | length > 0))
                    | (.metadata.namespace // "") + "/" + .kind + "/" + .metadata.name' ${config.homelab.cluster.payload}/*.yaml \
                    | grep -v '^cert-manager/' || true)
                  if [[ -n $scraped ]]; then
                    printf "Deployed for Alloy to scrape:\n%s\n" "$scraped" >&2
                    exit 1
                  fi
                  touch $out
                '';
            # Two homepage entries declaring one secret fail with a message naming both
            checks.homepage-secrets =
              let
                inherit
                  (inputs.nixpkgs.lib.nixosSystem {
                    modules = lib.attrValues self.nixosModules ++ [
                      self.lib.checks.fixture
                      { nixpkgs.hostPlatform = system; }
                      {
                        homelab.homepage = {
                          enable = true;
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
                    (self.lib.crds.pinned pkgs).gatewayAPI.crds;
              };
              lock-images = pkgs.callPackage ./nix/packages/lock-images { };
              lib-docs = inputs.docs.lib.docs.lib {
                inherit pkgs;
                paths.lib = ./nix/lib;
              };
              options-docs = inputs.docs.lib.docs.options {
                inherit pkgs;
                modules = lib.attrValues self.nixosModules;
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
