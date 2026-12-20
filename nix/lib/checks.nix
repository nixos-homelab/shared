{
  self,
  inputs,
  lib,
}:
{
  # A machine set up enough for the k3s module to evaluate and run, with the cluster's domain and issuer and a wheel
  # user for k8sss. For the checks here and in the other homelab repos, which import the k3s module with it
  fixture = {
    networking.hostName = "manifests";
    # k8sss makes the SSH keys of wheel users step-ca admins. The private half of this one is gone
    users.users.admin = {
      isNormalUser = true;
      uid = 1000;
      extraGroups = [ "wheel" ];
      openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN+kj02ez01d/NBAbS3ybonaf76LMymdbEblV9pHEwZj admin@example.org"
      ];
    };
    homelab.workloads = {
      domain = "example.org";
      acmeProvider = "letsencrypt-staging";
      gatewayClassName = "example";
    };
  };
  # cert-manager on the fixture, its issuers solving DNS-01 through one libdns provider. For the checks of modules that
  # run cert-manager or make Certificates
  certManagerFixture = {
    imports = [ self.nixosModules.cert-manager ];
    homelab.cert-manager =
      let
        webhook-config = {
          provider = "inwx";
          secretName = "dns-credentials";
        };
      in
      {
        acme-staging-issuer = { inherit webhook-config; };
        acme-production-issuer = { inherit webhook-config; };
      };
  };
  /**
    Checks what a set of NixOS modules sends to the cluster, on top of a k3s
    cluster on the fixture, without running one: every manifest against the
    Kubernetes schemas and those of the CRDs it uses, every container against
    pulling.

    # Example

    ```nix
    checks.manifests = inputs.homelab-shared.lib.checks.manifests {
      inherit pkgs;
      inputs = inputs // { homelab-media = self; };
      modules = lib.attrValues self.nixosModules ++ [ ./nix/hosts/plex.nix ];
    };
    ```

    # Arguments

    `pkgs`: nixpkgs

    `modules` (`[Module]`): the modules on the machine with k3s and the fixture

    `inputs` (`AttrSet`): the `inputs` of the modules, which host files import
    from: those of the caller, with its own flake under its input name

    `config` (`AttrSet`): a whole machine's NixOS configuration, in place of
    the machine of `modules`

    `name` (`String`): the check, `check-<name>`
  */
  manifests =
    let
      inherit (inputs.nixpkgs.lib) nixosSystem;
      inherit (inputs.homelab-networking.lib) crds;
    in
    {
      pkgs,
      modules ? [ ],
      inputs ? { },
      config ?
        (nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            self.nixosModules.k3s
            self.lib.checks.fixture
            { nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; }
          ]
          ++ modules;
        }).config,
      name ? "manifests",
    }:
    let
      pins = self.lib.pins.refs ../../.github/workflows/pins.yaml;
      pinned = self.lib.pins.locked ../../.github/pins.lock;
      # The JSON schemas of the Kubernetes minor the cluster runs, from the repository kubeconform reads them from by
      # default. Of its first patch release: the version is the consumer's k3s, from a nixpkgs that follows its own, and
      # keyed by the patch release a newer nixpkgs named a key pins.lock doesn't have
      schemas = "v${lib.versions.majorMinor config.homelab.cluster.kubernetesVersion}.0-standalone-strict";
      kubernetesSchemas = pinned "kubernetes-json-schema-${schemas}" pins."yannh/kubernetes-json-schema" (
        hash:
        pkgs.fetchFromGitHub {
          owner = "yannh";
          repo = "kubernetes-json-schema";
          rev = pins."yannh/kubernetes-json-schema";
          sparseCheckout = [ schemas ];
          inherit hash;
        }
      );
      inherit (crds.pinned pkgs) gatewayAPI;
      manifests = config.homelab.cluster.payload;
      # What the node imports at start
      preloaded = pkgs.writeText "preloaded-images" (
        lib.concatMapStrings (i: "${i.imageName}:${i.imageTag}\n") (
          lib.filter (i: i ? imageName) config.homelab.cluster.images
        )
      );
    in
    pkgs.runCommand "check-${name}"
      {
        # What was checked, to look at when it fails
        passthru = {
          inherit manifests;
          inherit (config.homelab.cluster) imageLocks;
          sourceLocks = lib.recursiveUpdate config.homelab.cluster.sourceLocks {
            ${toString ../../.github/pins.lock} = lib.listToAttrs (
              map (pin: lib.nameValuePair pin.key pin.unlocked) [ kubernetesSchemas ]
            );
          };
        };
        nativeBuildInputs = [
          pkgs.kubeconform
          pkgs.yq-go
          (pkgs.python3.withPackages (p: [ p.pyyaml ]))
        ];
      }
      ''
        mkdir crds schemas
        for f in ${manifests}/*.yaml; do
          yq ea -N '(select(.kind == "List") | .items[]), select(.kind != "List")
            | select(.kind == "CustomResourceDefinition")' "$f" -s '"crds/" + .metadata.name + ".yaml"'
        done
        ${lib.concatImapStrings (
          i: crd: "cp ${crd} crds/runtime-${toString i}.yaml\n"
        ) config.homelab.cluster.runtimeCRDs}
        yq e -N 'select(.kind == "CustomResourceDefinition")' ${gatewayAPI.src} -s '"crds/" + .metadata.name + ".yaml"'
        (cd schemas && FILENAME_FORMAT='{fullgroup}-{kind}-{version}' \
          python3 ${pkgs.kubeconform.src}/scripts/openapi2jsonschema.py ../crds/*.yaml >/dev/null)
        # yannh's schemas leave out CustomResourceDefinition itself
        kubeconform -strict -summary -skip CustomResourceDefinition \
          -schema-location '${kubernetesSchemas.src}/${schemas}/{{.ResourceKind}}{{.KindSuffix}}.json' \
          -schema-location 'schemas/{{.Group}}-{{.ResourceKind}}-{{.ResourceAPIVersion}}.json' \
          ${manifests}/*.yaml
        # Every image comes preloaded from Nix, so nothing may be pulled
        pulled=$(yq e -N '(.items[]? // .)
          | select(.kind | test("^(Pod|Deployment|DaemonSet|StatefulSet|ReplicaSet|Job|CronJob)$"))
          | [.spec.jobTemplate.spec.template.spec, .spec.template.spec, .spec] | map(select(. != null)) | .[0]
          | (.containers // []) + (.initContainers // []) | .[] | .image' ${manifests}/*.yaml \
          | sort -u | grep -vxFf ${preloaded} || true)
        if [[ -n $pulled ]]; then
          printf "Not preloaded, so pulled at runtime:\n%s\n" "$pulled" >&2
          exit 1
        fi
        touch $out
      '';
  # Evaluates each feature of `features` (name -> module) on two machines. One has the feature, the k3s runner, the host
  # module of the README of shared, `host` and `hosts.<name>`, each of which `readme` has to quote as it is; the host
  # modules get `inputs` and homelab-shared as `inputs`. On the other the feature is alone, so it fails where the feature
  # defines options of a module it does not import. A failure names the feature and the machine
  alone =
    let
      inherit (inputs.nixpkgs.lib) nixosSystem;
    in
    {
      pkgs,
      features,
      host ? null,
      hosts ? { },
      readme ? null,
      inputs ? { },
    }:
    let
      hostModules =
        name:
        lib.unique (
          [ ../host.nix ] ++ lib.optional (host != null) host ++ lib.optional (hosts ? ${name}) hosts.${name}
        );
      machine =
        modules:
        (nixosSystem {
          specialArgs.inputs = {
            homelab-shared = self;
          }
          // inputs;
          modules = [
            {
              fileSystems."/" = {
                device = "/dev/disk/by-label/root";
                fsType = "ext4";
              };
              boot.loader.grub.device = "nodev";
              nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
              system.stateVersion = lib.trivial.release;
            }
          ]
          ++ modules;
        }).config;
      withRunner =
        name: feature:
        builtins.addErrorContext "while evaluating the feature ${name} with k3s and the host modules"
          (machine (
            [
              feature
              self.nixosModules.k3s
            ]
            ++ hostModules name
          )).system.build.toplevel.drvPath;
      # The check of the module system that every definition has its option, which needs no values
      withoutRunner =
        name: feature:
        builtins.addErrorContext
          "while evaluating the feature ${name} alone, without a runner or host modules"
          (lib.attrNames (machine [ feature ]));
      unknown = lib.attrNames (removeAttrs hosts (lib.attrNames features));
      unquoted = lib.filter (file: !lib.hasInfix (builtins.readFile file) (builtins.readFile readme)) (
        lib.optional (host != null) host ++ lib.attrValues hosts
      );
    in
    assert lib.assertMsg (
      unknown == [ ]
    ) "hosts has ${lib.concatStringsSep ", " unknown}, which features does not have";
    assert lib.assertMsg (unquoted == [ ])
      "The README does not quote ${
        lib.concatMapStringsSep ", " (file: "${baseNameOf (dirOf file)}/${baseNameOf file}") unquoted
      } as it is";
    pkgs.writeText "alone" (
      lib.concatStrings (
        lib.mapAttrsToList (
          name: feature:
          builtins.deepSeq (withoutRunner name feature) "${name} ${builtins.unsafeDiscardOutputDependency (withRunner name feature)}\n"
        ) features
      )
    );
  # Fails when a flake.lock has more than one node for a nixos-homelab repo. Two copies of one repo's modules declare
  # their options twice, which stops the eval deep in a trace; this names the inputs that bring each copy, so the
  # consumer can add the missing follows
  flakeLock =
    { pkgs, lockFile }:
    let
      inherit (lib.importJSON lockFile) nodes;
      homelab = lib.filterAttrs (_: node: (node.locked.owner or null) == "nixos-homelab") nodes;
      duplicates = lib.filterAttrs (_: keys: lib.length keys > 1) (
        lib.groupBy (key: homelab.${key}.locked.repo) (lib.attrNames homelab)
      );
      # The inputs locked to a node: "<node>.<input>", root being this flake
      owners =
        key:
        lib.concatLists (
          lib.mapAttrsToList (
            owner: node:
            lib.mapAttrsToList (input: _: "${owner}.${input}") (
              lib.filterAttrs (_: target: target == key) (node.inputs or { })
            )
          ) nodes
        );
      report = lib.concatStrings (
        lib.mapAttrsToList (
          repo: keys:
          "nixos-homelab/${repo} is locked ${toString (lib.length keys)} times:\n"
          + lib.concatMapStrings (
            key: "  ${homelab.${key}.locked.rev} through ${lib.concatStringsSep ", " (owners key)}\n"
          ) keys
        ) duplicates
      );
    in
    pkgs.runCommand "flake-lock" { inherit report; } (
      if duplicates == { } then
        "touch $out"
      else
        ''
          printf '%s' "$report" >&2
          echo 'Make all but one of each follow the flake input of that repo' >&2
          exit 1
        ''
    );
  /**
    Fails when `flake-edit follow` would add or remove a follows in
    `flake`, and prints the change. It reads the lock offline and leaves
    `follows = ""` alone. `nix run --inputs-from . nixpkgs#flake-edit --
    follow` applies the change and relocks; put the lines in the form of
    the flake after it.

    # Example

    ```nix
    checks.flake-follows = inputs.homelab-shared.lib.checks.flakeFollows {
      inherit pkgs;
      flake = ./flake.nix;
      lockFile = ./flake.lock;
    };
    ```

    # Arguments

    `pkgs`: nixpkgs

    `flake` (`Path`): the `flake.nix`

    `lockFile` (`Path`): the `flake.lock` of `flake`

    `config` (`Path`): a flake-edit configuration, for nested inputs to
    leave alone in `follow.ignore` (*optional*)
  */
  flakeFollows =
    {
      pkgs,
      flake,
      lockFile,
      config ? null,
    }:
    pkgs.runCommand "flake-follows" { nativeBuildInputs = [ pkgs.flake-edit ]; } ''
      install -m 644 ${flake} flake.nix
      install -m 644 ${lockFile} flake.lock
      flake-edit --no-lock --no-cache --non-interactive follow ${
        lib.optionalString (config != null) "--config ${config}"
      } >/dev/null
      if ! diff -u ${flake} flake.nix >&2; then
        echo 'flake-edit follow would change these follows' >&2
        exit 1
      fi
      touch $out
    '';
}
