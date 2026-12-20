{ lib, ... }:
with builtins;
rec {
  /**
    Build a Kubernetes `Namespace` manifest for `namespace`.

    # Arguments

    `namespace` (`String`): The namespace's name

    # Example

    ```nix
    createNamespace { namespace = "media"; }
    => { apiVersion = "v1"; kind = "Namespace"; metadata.name = "media"; }
    ```
  */
  createNamespace =
    { namespace }:
    {
      apiVersion = "v1";
      kind = "Namespace";
      metadata.name = namespace;
    };
  /**
    Put Kubernetes objects under the typed resources of kubenix, the value
    for `kubernetes.api.resources`, so the types check each object.
    kubenix keys resources by group, version, kind and name: two objects
    with the same four fail the evaluation, whatever their namespaces. An
    object without a namespace keeps none.

    # Arguments

    `objects` (`[AttrSet]`): The objects, as `fromYAML` of
    nix-kube-generators returns them

    # Example

    ```nix
    kubernetes.api.resources = k8s.toResources (kubelib.fromYAML (builtins.readFile ./rbac.yaml));
    ```
  */
  toResources =
    objects:
    let
      keyed = map (
        object:
        let
          groupVersion = lib.splitString "/" object.apiVersion;
        in
        {
          path = [
            (if length groupVersion == 1 then "core" else head groupVersion)
            (lib.last groupVersion)
            object.kind
            object.metadata.name
          ];
          inherit object;
        }
      ) objects;
      collisions = lib.filter (same: length same > 1) (
        attrValues (lib.groupBy ({ path, ... }: lib.concatStringsSep "/" path) keyed)
      );
      describe =
        same:
        "${(head same).object.apiVersion} ${(head same).object.kind} ${(head same).object.metadata.name} in the namespaces ${
          lib.concatMapStringsSep ", " ({ object, ... }: object.metadata.namespace or "(none)") same
        }";
    in
    if collisions != [ ] then
      throw "k8s.toResources: kubenix keys resources by group, version, kind and name, so these objects would merge: ${
        lib.concatMapStringsSep "; " describe collisions
      }"
    else
      lib.mkMerge (
        map (
          { path, object }: lib.setAttrByPath path (lib.recursiveUpdate { metadata.namespace = null; } object)
        ) keyed
      );
  /**
    Replace every character in `string` that doesn't match `validCharsRE`
    with `replaceWith`.

    # Arguments

    `validCharsRE` (`String`): A regular expression matched against each
    character individually

    `replaceWith` (`String`): The replacement for characters that don't
    match

    `string` (`String`): The string to sanitize

    # Example

    ```nix
    replaceInvalidCharacters "[a-z0-9-]" "-" "My_Path/To.File"
    => "-y--ath--o--ile"
    ```
  */
  replaceInvalidCharacters =
    validCharsRE: replaceWith: string:
    lib.concatStrings (
      map (c: if match validCharsRE c == null then replaceWith else c) (lib.stringToCharacters string)
    );
  /**
    Turn a filesystem path into a name safe for use as a Kubernetes
    resource or volume mount name: strips the leading `/`, lowercases it,
    and replaces every character outside `[a-z0-9-]` with `-`. If the
    result is longer than 63 characters (the usual Kubernetes name length
    limit), it's truncated to 54 characters plus a `-` and an 8-character
    hash of the full cleaned name, to stay under the limit without losing
    uniqueness.

    # Arguments

    `path` (`String`): The path to convert

    # Example

    ```nix
    pathToMountName "/data/media/downloads"
    => "data-media-downloads"
    ```
  */
  pathToMountName =
    path:
    let
      cleaned = replaceInvalidCharacters "[a-z0-9-]" "-" (
        lib.toLower (lib.strings.removePrefix "/" path)
      );
    in
    if lib.stringLength cleaned > 63 then
      ((substring 0 54 cleaned) + "-" + (substring 0 8 (hashString "sha256" cleaned)))
    else
      cleaned;
  /**
    Build a derivation that applies `patch` to the single manifest `src`
    via `kubectl kustomize`, and returns the patched manifest.

    # Arguments

    `pkgs`: nixpkgs

    `src`: The manifest file to patch

    `patch`: The kustomize patch file to apply

    # Example

    ```nix
    k8s.patchManifest { inherit pkgs; } ./deployment.yaml ./patches/replicas.yaml
    ```
  */
  patchManifest =
    { pkgs, ... }:
    src: patch:
    pkgs.stdenvNoCC.mkDerivation {
      name = "k8s-patch-manifest";

      phases = [
        "buildPhase"
        "installPhase"
      ];

      buildPhase = ''
        runHook preBuild
        cp ${src} resource.yaml
        cp ${patch} patch.yaml
        cat >kustomization.yaml <<EOF
        apiVersion: kustomize.config.k8s.io/v1beta1
        kind: Kustomization
        resources: [resource.yaml]
        patches: [{path: patch.yaml}]
        EOF
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        ${lib.getExe pkgs.kubectl} kustomize . -o "$out"
        runHook postInstall
      '';
    };
}
