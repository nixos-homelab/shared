{ lib, ... }:
{
  /**
    The type of a feature: a NixOS module of a flake, in its `homelab.features.<name>`, that it exports as
    `nixosModules.<name>`. The key, of the flake's store path and the name, makes a feature evaluate once however many
    modules import it, and two copies of one flake fail on the options they both declare.

    # Arguments

    `self`: the flake that defines the features
  */
  type =
    self:
    let
      feature = lib.types.deferredModule // {
        name = "homelabFeature";
        # Without it the declaration of the option replaces the type with a plain deferredModule and drops the merge
        substSubModules = _: feature;
        merge =
          loc: defs:
          let
            id = "${toString self.outPath}#homelabFeatures.${lib.last loc}";
          in
          {
            key = id;
            _class = "nixos";
            _file = id;
            imports = [ (lib.types.deferredModule.merge loc defs) ];
          };
      };
    in
    feature;
}
