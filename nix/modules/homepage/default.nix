{
  config,
  inputs,
  self,
  ...
}:
let
  inherit (config.homelab.features) cluster homepage-contract;
in
{
  homelab.features.homepage =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      ccfg = config.homelab.cluster;
      cfg = config.homelab.homepage;
      kubelib = inputs.kube-generators.lib { inherit pkgs; };
      named = lib.filter ({ value, ... }: value.enable) (
        lib.concatLists (
          lib.mapAttrsToList (
            section: lib.mapAttrsToList (name: value: lib.nameValuePair "services.${section}.${name}" value)
          ) cfg.services
        )
        ++ lib.mapAttrsToList (name: lib.nameValuePair "widgets.${name}") cfg.widgets
      );
      entries = map ({ value, ... }: value) named;
      secrets = lib.sortOn ({ name, ... }: name) (
        lib.concatMap (entry: lib.attrsToList entry.secrets) entries
      );
      secretOwners = lib.zipAttrs (map ({ name, value }: lib.mapAttrs (_: _: name) value.secrets) named);
      # Attribute names can't carry the store path's string context
      backgroundAsset = "background.${builtins.unsafeDiscardStringContext (lib.last (lib.splitString "." "${cfg.backgroundImage}"))}";
      assets = pkgs.stdenvNoCC.mkDerivation {
        name = "assets";
        phases = [ "installPhase" ];
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/app/public/assets"
          ${lib.join "\n" (
            lib.mapAttrsToList (
              dest: src: "cp ${src} $out/app/public/assets/${lib.escapeShellArg dest}"
            ) cfg.assets
          )}
          runHook postInstall
        '';
      };
      image = pkgs.dockerTools.buildImage {
        name = "cluster.local/homepage";
        fromImage = pkgs.dockerTools.pullImage {
          imageName = "ghcr.io/gethomepage/homepage";
          imageDigest = "sha256:baffd41118d17202632c4c86d07bed10bd853115630dcbbe4907442742a594b8";
          sha256 = "sha256-VRkoBsahzKSNPdiBszWGeNq8ayfe6NEeuzFf9Fqgnbc=";
          os = "linux";
          arch = "x86_64";
        };
        copyToRoot = [ assets ] ++ lib.optionals cfg.debug ccfg.debugTools;
        runAsRoot = ''
          #!${pkgs.runtimeShell}
          cp -r /app/.next/server/pages /app/.next/server/pages-template
        '';
        config.WorkingDir = "/app";
        config.Entrypoint = [
          # The base image's /bin/sh, so the layer carries no bash and glibc
          "${pkgs.writeScript "setup-pages" ''
            #!/bin/sh
            cp -r /app/.next/server/pages-template/. /app/.next/server/pages/.
            exec "$@"
          ''}"
        ];
        config.Cmd = [
          "node"
          "server.js"
        ];
      };
      toSortedList =
        attrs:
        map
          (
            { name, value }:
            {
              inherit name;
              value = lib.removeAttrs value [
                "enable"
                "sort"
              ];
            }
          )
          (
            lib.sortOn ({ name, value }: value.sort) (
              lib.filter ({ name, value }: value.enable) (lib.attrsToList attrs)
            )
          );
      fields = lib.concatLists (lib.attrValues cfg.secretFiles);
      fileVar = key: "HOMEPAGE_FILE_${lib.removePrefix "HOMEPAGE_VAR_" key}";
      fileEnv = lib.genAttrs' fields (
        key: lib.nameValuePair (fileVar key) { value = "/run/homepage/${key}"; }
      );
      fromFiles = lib.replaceStrings (map (key: "{{${key}}}") fields) (
        map (key: "{{${fileVar key}}}") fields
      );
      configData = lib.mapAttrs (_: fromFiles) {
        "kubernetes.yaml" = builtins.toJSON { mode = "cluster"; };
        "bookmarks.yaml" = builtins.toJSON (
          lib.mapAttrsToList (category: contents: {
            "${category}" = map ({ name, value }: { "${name}" = [ value ]; }) (toSortedList contents);
          }) cfg.bookmarks
        );
        "services.yaml" = builtins.toJSON (
          lib.mapAttrsToList (category: contents: {
            "${category}" = map ({ name, value }: {
              ${name} = lib.removeAttrs value [
                "egress"
                "secrets"
              ];
            }) (toSortedList contents);
          }) cfg.services
        );
        "widgets.yaml" = builtins.toJSON (
          map (
            { name, value }:
            {
              ${name} = value.settings;
            }
          ) (toSortedList cfg.widgets)
        );
        "docker.yaml" = "";
        "settings.yaml" = builtins.toJSON {
          disableUpdateCheck = true;
          background = "/assets/${backgroundAsset}";
          cardBlur = "xs";
          # The module repos declare the sections, so with none of them there are none
          layout = map (
            { name, value }:
            {
              ${name} =
                if value ? layout then
                  (lib.removeAttrs value.layout [ "additionalSettings" ]) // value.layout.additionalSettings or { }
                else
                  { };
            }
          ) (toSortedList (cfg.sections or { }));
        };
        "proxmox.yaml" = "";
        "custom.css" = "";
        "custom.js" = "";
      };
    in
    {
      imports = [
        cluster
        homepage-contract
        inputs.setup-secrets.nixosModules.default
      ];
      options.homelab.homepage = {
        enable = lib.mkEnableOption "homepage" // {
          default = true;
        };
        debug = lib.mkEnableOption "debug mode";
        envByName = lib.mkOption {
          description = "Additional environment options to add to the homepage container";
          type = lib.types.attrsOf lib.types.anything;
          default = { };
        };
        backgroundImage = lib.mkOption {
          description = "Background image";
          type = lib.types.path;
          # "Stars over the Dunes and Mount Herard" by NPS/Patrick Myers, public domain:
          # https://commons.wikimedia.org/wiki/File:Stars_over_the_Dunes_and_Mount_Herard_(52548424900).jpg
          default = ./background.jpg;
          defaultText = lib.literalExpression "./background.jpg";
        };
        assets = lib.mkOption {
          description = "Assets to embed in the homepage image, <EMBEDDED-NAME> -> <PATH>";
          type = lib.types.attrsOf lib.types.path;
          default = { };
        };
      };
      config = lib.mkIf cfg.enable {
        assertions =
          lib.mapAttrsToList (secret: owners: {
            assertion = lib.length owners == 1;
            message = "homelab.homepage.${lib.concatStringsSep " and homelab.homepage." owners} declare the secret ${secret}; it is one Secret in the namespace homepage, so one entry declares it";
          }) secretOwners
          ++ [
            {
              assertion = lib.allUnique (map fileVar fields);
              message = "Homepage Secret fields must have unique placeholder names after removing HOMEPAGE_VAR_.";
            }
          ];
        homelab.homepage.providedBy = [ "homepage" ];
        homelab.homepage.secretFiles = lib.listToAttrs (
          map ({ name, value }: lib.nameValuePair name (lib.attrNames value.data)) secrets
        );
        setup-secrets.destinations = map (
          { name, value }:
          self.lib.setup-secrets.kubeSecretDestination pkgs {
            logPrefix = "Homepage (${value.label})";
            namespace = "homepage";
            inherit name;
            inherit (value) data;
          }
        ) secrets;
        homelab.homepage.assets.${backgroundAsset} = cfg.backgroundImage;
        # The CPU, memory and network of the node, read by homepage from inside its own pod (systeminformation), not
        # through the metrics API
        homelab.homepage.widgets.resources = {
          enable = lib.mkDefault true;
          settings = lib.mkDefault {
            backend = "resources";
            expanded = true;
            cpu = true;
            memory = true;
            network = "default";
          };
        };
        homelab.cluster.images = [ image ];
        homelab.kubernetes.submodules.instances.homepage = {
          submodule = "workload";
          args = {
            allowEgress = [
              "apiserver"
            ]
            ++ lib.sort lib.lessThan (lib.concatMap (entry: entry.egress) entries);
            ingressPort = 3000;
            gateway.subdomain = null;
            ports.web = 3000;
            container = {
              image = "${image.buildArgs.name}:${image.imageTag}";
              imagePullPolicy = "Never";
              # Make all referenced env vars optional. Homepage can handle some values not being present
              env =
                (lib.mapAttrs (
                  _name: spec:
                  if lib.isAttrs spec && spec ? valueFrom then
                    (
                      if spec.valueFrom ? configMapKeyRef then
                        lib.recursiveUpdate spec { valueFrom.configMapKeyRef.optional = true; }
                      else
                        (
                          if spec.valueFrom ? secretKeyRef then
                            lib.recursiveUpdate spec { valueFrom.secretKeyRef.optional = true; }
                          else
                            spec
                        )
                    )
                  else if lib.isAttrs spec then
                    spec
                  else
                    { value = spec; }
                ) cfg.envByName)
                // fileEnv
                // {
                  HOMEPAGE_ALLOWED_HOSTS.value = config.homelab.workloads.domain;
                  PUID.value = "1000";
                  PGID.value = "1000";
                };
              envFrom = map (
                spec:
                if lib.isAttrs spec then
                  (
                    if spec ? configMapRef then
                      lib.recursiveUpdate spec { configMapRef.optional = true; }
                    else
                      (if spec ? secretRef then lib.recursiveUpdate spec { secretRef.optional = true; } else spec)
                  )
                else
                  spec
              ) (lib.sortOn builtins.toJSON cfg.envFrom);
              livenessProbe.httpGet.port = "web";
              readinessProbe.httpGet.port = "web";
              volumeMounts =
                lib.genAttrs'
                  [
                    "custom.js"
                    "custom.css"
                    "bookmarks.yaml"
                    "docker.yaml"
                    "kubernetes.yaml"
                    "proxmox.yaml"
                    "services.yaml"
                    "settings.yaml"
                    "widgets.yaml"
                  ]
                  (
                    filename:
                    lib.nameValuePair "/app/config/${filename}" {
                      name = "config";
                      subPath = filename;
                    }
                  )
                // {
                  "/run/homepage" = lib.mkIf (fields != [ ]) {
                    name = "credentials";
                    readOnly = true;
                  };
                  "/app/.next/server/pages".name = "pages";
                  "/app/config/logs".name = "logs";
                };
            };
          };
          # In the manifest with the namespace, as `homepage-static` came before it (see cert-manager)
          config.kubernetes.api.resources = self.lib.k8s.toResources (
            kubelib.fromYAML (builtins.readFile ./homepage.yaml)
          );
          config.kubernetes.resources = {
            configMaps.homepage.data = configData;
            # Homepage opens every HOMEPAGE_FILE on each substitution. Supply empty files
            # until the optional Secrets arrive, or one missing tile breaks the whole page.
            configMaps.homepage-defaults = lib.mkIf (fields != [ ]) {
              data = lib.genAttrs fields (_: "");
            };
            deployments.homepage.spec.template = {
              # A subPath mount never follows its ConfigMap, so the pod is replaced when the config changes
              metadata.annotations."cluster.local/config-checksum" = builtins.hashString "sha256" (
                builtins.toJSON configData
              );
              spec = {
                serviceAccountName = "homepage";
                volumes = {
                  credentials = lib.mkIf (fields != [ ]) {
                    projected.sources = [
                      { configMap.name = "homepage-defaults"; }
                    ]
                    ++ lib.mapAttrsToList (name: keys: {
                      secret = {
                        inherit name;
                        optional = true;
                        items = map (key: {
                          inherit key;
                          path = key;
                        }) keys;
                      };
                    }) cfg.secretFiles;
                  };
                  config.configMap.name = "homepage";
                  logs.emptyDir = { };
                  pages.emptyDir = { };
                };
              };
            };
          };
        };
      };
    };
}
