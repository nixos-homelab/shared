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
  homelab.features.cert-manager =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ccfg = config.homelab.cluster;
      cfg = config.homelab.cert-manager;
      kubelib = inputs.kube-generators.lib { inherit pkgs; };
      # The chart's version is the tag in pins.yaml, its hash in pins.lock, so the chart, its CRDs and images.lock move
      # together in one bump and no input a consumer overrides can pick a version these locks don't have
      version = (self.lib.pins.refs ../../../.github/workflows/pins.yaml)."cert-manager/cert-manager";
      chart = self.lib.pins.locked ../../../.github/pins.lock "cert-manager-chart" version (
        hash:
        kubelib.downloadHelmChart {
          repo = "https://charts.jetstack.io/";
          chart = "cert-manager";
          inherit version;
          chartHash = hash;
        }
      );
      rendered = kubelib.buildHelmChart {
        name = "cert-manager";
        namespace = "cert-manager";
        chart = chart.src;
        values = {
          crds.enabled = true;
          config.enableGatewayAPI = true;
          podLabels = {
            "cluster.local/apiserver-egress" = "allow";
            "cluster.local/internet-egress" = "allow";
            # The controller calls the webhook (`webhook` below)
            "cluster.local/cert-manager-webhook-egress" = "allow";
          };
          webhook.podLabels."cluster.local/apiserver-egress" = "allow";
          cainjector.podLabels."cluster.local/apiserver-egress" = "allow";
          # Cilium copies each Gateway's TLS Secret into cilium-secrets, cert-manager's annotations included, and cainjector
          # then looked for the owning Certificate there: an error for every copy at every resync
          cainjector.extraArgs = [ "--ignore-namespaces=cilium-secrets" ];
          # A Helm post-install hook, which waits for the API once at install. Applied by k3s it runs at every fresh boot,
          # racing the controller and cainjector, and fails for good once its retries are up before they're Ready
          startupapicheck.enabled = false;
        };
      };
      # The chart's images, preloaded from images.lock
      certManager = self.lib.images.chart pkgs ./images.lock rendered;
      webhook = pkgs.buildGo126Module rec {
        name = "cert-manager-webhook-libdns";
        version = "1.1.1-inwx-fix";
        meta.mainProgram = "cert-manager-webhook-libdns";
        src = pkgs.fetchFromGitHub {
          owner = "andsens";
          repo = name;
          rev = "822a5ddb8ee35358d040bab1cf6ef3246a18f6c0";
          hash = "sha256-/7oY2Yt+YWcv6tY/vBOUiWr00hW9fIAsqtDs2wGQ9gk=";
        };
        proxyVendor = true;
        vendorHash = "sha256-8XsRK1BR/D2hv18Dko/T99tuFzHBWE07r6PF4CRoqkA=";
        subPackages = [ "." ];
        ldflags = [
          "-s"
          "-w"
        ];

        doCheck = false; # Tests require kubebuilder running through `make test`
      };
      webhookImage = pkgs.dockerTools.buildImage {
        name = "cluster.local/${webhook.name}";
        copyToRoot = [
          webhook
          pkgs.cacert
        ]
        ++ lib.optionals cfg.debug ccfg.debugTools;
        config.User = "1001:1001";
        config.Entrypoint = [
          (pkgs.lib.getExe webhook)
        ];
      };
      libdnsWebhookConfig = lib.types.submodule {
        options = {
          provider = lib.mkOption {
            description = "Name of the DNS provider";
            type = lib.types.str;
          };
          secretName = lib.mkOption {
            description = "Name of the DNS provider credentials secret in the cert-manager namespace";
            type = lib.types.str;
          };
        };
      };
    in
    {
      imports = [
        cluster
        inputs.homelab-monitoring.nixosModules.alloy-contract
        inputs.homelab-monitoring.nixosModules.grafana-contract
      ];
      options.homelab.cert-manager = {
        enable =
          lib.mkEnableOption "cert-manager, its ClusterIssuers and the libdns webhook of their DNS-01 solver"
          // {
            default = true;
          };
        debug = lib.mkEnableOption "debug mode";
        acme-staging-issuer.webhook-config = lib.mkOption {
          description = "LibDNS webhook configuration for the ACME staging issuer";
          type = libdnsWebhookConfig;
        };
        acme-production-issuer.webhook-config = lib.mkOption {
          description = "LibDNS webhook configuration for the ACME production issuer";
          type = libdnsWebhookConfig;
        };
      };
      config = lib.mkMerge [
        {
          # Without cert-manager too, so the modules that make Certificates evaluate wherever they're imported
          homelab.kubernetes.kubernetes.customTypes = lib.concatMap self.lib.crd2types.customTypes (
            lib.filter (d: d.kind or null == "CustomResourceDefinition") (
              kubelib.fromYAML (builtins.readFile rendered)
            )
          );
        }
        (lib.mkIf cfg.enable {
          # Staging until the production issuer is chosen, as a new host that fails to get its certificates retries into
          # the rate limits of production
          homelab.workloads.acmeProvider = lib.mkDefault "letsencrypt-staging";
          homelab.cluster.imageLocks.${toString ./images.lock} = certManager.refs;
          homelab.cluster.sourceLocks.${toString ../../../.github/pins.lock}.${chart.key} = chart.unlocked;
          homelab.cluster.images = [ webhookImage ] ++ certManager.images;
          homelab.kubernetes.submodules.instances.cert-manager = {
            submodule = "manifest";
            config = {
              # The chart and the webhook in the manifest with the namespace, which kubenix puts first with the CRDs: k3s
              # applies manifests in the order of their names, the kinds of a manifest in their order in it, and after a
              # failure everything again 15 s later. `cert-manager-helm` came before this one, which kept the controller and
              # its webhook waiting for that second pass
              kubernetes.objects = kubelib.fromYAML (builtins.readFile certManager.manifest);
              kubernetes.api.resources = self.lib.k8s.toResources (
                kubelib.fromYAML (builtins.readFile ./cert-manager-webhook-libdns.yaml)
              );
              kubernetes.resources =
                let
                  acmeIssuer = server: privateKey: webhook-config: {
                    metadata.namespace = null;
                    spec.acme = {
                      inherit server;
                      privateKeySecretRef.name = privateKey;
                      solvers = [
                        {
                          dns01.webhook = {
                            groupName = "cluster.local";
                            solverName = "libdns";
                            config = {
                              inherit (webhook-config) provider;
                              secretRef = {
                                namespace = "cert-manager";
                                name = webhook-config.secretName;
                              };
                            };
                          };
                        }
                      ];
                    };
                  };
                in
                {
                  namespaces.cert-manager.metadata.namespace = null;
                  clusterIssuers = {
                    selfsigned = {
                      metadata.namespace = null;
                      spec.selfSigned = { };
                    };
                    letsencrypt-staging =
                      acmeIssuer "https://acme-staging-v02.api.letsencrypt.org/directory" "letsencrypt-staging"
                        cfg.acme-staging-issuer.webhook-config;
                    letsencrypt-production =
                      acmeIssuer "https://acme-v02.api.letsencrypt.org/directory" "letsencrypt-production"
                        cfg.acme-production-issuer.webhook-config;
                  };
                  roles."cert-manager-webhook-libdns:secret-reader" = {
                    metadata.labels."app.kubernetes.io/name" = "cert-manager-webhook-libdns";
                    rules = [
                      {
                        apiGroups = [ "" ];
                        resources = [ "secrets" ];
                        resourceNames = [
                          cfg.acme-staging-issuer.webhook-config.secretName
                          cfg.acme-production-issuer.webhook-config.secretName
                        ];
                        verbs = [
                          "get"
                          "watch"
                        ];
                      }
                    ];
                  };
                };
              submodules.instances = {
                # The webhook of the release: the controller and the API server call it
                webhook = {
                  name = "cert-manager-webhook";
                  submodule = "pods";
                  args = {
                    selector = {
                      "app.kubernetes.io/name" = "webhook";
                      "app.kubernetes.io/component" = "webhook";
                      "app.kubernetes.io/instance" = "cert-manager";
                    };
                    ports.https = {
                      containerPort = 10250;
                      from = [
                        "pods"
                        "apiserver"
                      ];
                    };
                  };
                };
                webhook-libdns = {
                  name = "cert-manager-webhook-libdns";
                  submodule = "deployment";
                  args = {
                    allowEgress = [
                      "apiserver"
                      "internet"
                    ];
                    ports.https = {
                      containerPort = 8443;
                      from = [ "apiserver" ];
                    };
                    container = {
                      image = "${webhookImage.buildArgs.name}:${webhookImage.imageTag}";
                      imagePullPolicy = "Never";
                      args = [
                        "--tls-cert-file=/tls/tls.crt"
                        "--tls-private-key-file=/tls/tls.key"
                        "--secure-port=8443"
                      ];
                      env.GROUP_NAME.value = "cluster.local";
                      livenessProbe.httpGet = {
                        scheme = "HTTPS";
                        path = "/healthz";
                        port = "https";
                      };
                      readinessProbe.httpGet = {
                        scheme = "HTTPS";
                        path = "/healthz";
                        port = "https";
                      };
                      volumeMounts."/tls" = {
                        name = "tls";
                        readOnly = true;
                      };
                    };
                  };
                  config.kubernetes.resources.deployments.cert-manager-webhook-libdns.spec.template.spec = {
                    serviceAccountName = "cert-manager-webhook-libdns";
                    securityContext.fsGroup = 1001;
                    volumes.tls.secret.secretName = "cert-manager-webhook-libdns-tls";
                  };
                };
                webhook-libdns-service = {
                  name = "cert-manager-webhook-libdns";
                  submodule = "service";
                  args.ports.https = {
                    port = 443;
                    targetPort = 8443;
                  };
                };
              };
            };
          };
        })
      ];
    };
}
