checks:
{ self, ... }:
{
  perSystem =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      checks = {
        flake-lock = checks.flakeLock {
          inherit pkgs;
          lockFile = self.outPath + "/flake.lock";
        };
        flake-follows = checks.flakeFollows {
          inherit pkgs;
          flake = self.outPath + "/flake.nix";
          lockFile = self.outPath + "/flake.lock";
        };
        deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
          deadnix --fail --no-lambda-pattern-names ${self}
          touch $out
        '';
        formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
          find ${self} -name '*.nix' -exec nixfmt --check {} +
          touch $out
        '';
      }
      // lib.optionalAttrs (config.legacyPackages ? nixosTests) {
        nixos-tests = pkgs.writeText "nixos-tests" (
          lib.concatMapStringsSep "\n" (test: builtins.unsafeDiscardOutputDependency test.drvPath) (
            lib.attrValues config.legacyPackages.nixosTests
          )
        );
      };
    };
}
