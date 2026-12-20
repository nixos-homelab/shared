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
