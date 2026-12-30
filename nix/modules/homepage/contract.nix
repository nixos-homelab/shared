{
  homelab.features.homepage-contract =
    { lib, config, ... }:
    let
      cfg = config.homelab.homepage;
      effects = {
        egress = lib.mkOption {
          description = "Workloads homepage connects to for this entry. Where homepage runs and the entry is enabled, they go into the `allowEgress` of homepage";
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        secrets = lib.mkOption {
          description = "Secrets homepage reads for this entry, <SECRET-NAME> -> {data, label}. Where homepage runs and the entry is enabled, setup-secrets writes each into the homepage namespace and homepage reads the fields from files";
          type = lib.types.attrsOf (
            lib.types.submodule (
              { config, ... }:
              {
                options = {
                  data = lib.mkOption {
                    description = "Fields of the Secret (the placeholder names in homepage), <FIELD> -> <SETUP-SECRETS-SOURCE>";
                    type = lib.types.attrsOf lib.types.str;
                  };
                  label = lib.mkOption {
                    description = "Names the setup-secrets destination: `Homepage (<label>)`";
                    type = lib.types.str;
                    default = lib.concatStringsSep ", " (lib.attrValues config.data);
                    defaultText = lib.literalMD "the sources of `data`, joined with `, `";
                  };
                };
              }
            )
          );
          default = { };
        };
      };
    in
    {
      options.homelab.homepage = {
        providedBy = lib.mkOption {
          description = "Modules that run homepage on this host, each adding its name where it is on";
          type = lib.types.listOf lib.types.str;
          default = [ ];
          internal = true;
        };
        present = lib.mkOption {
          description = "Whether homepage runs on this host";
          type = lib.types.bool;
          default = cfg.providedBy != [ ];
          defaultText = lib.literalExpression "config.homelab.homepage.providedBy != [ ]";
          readOnly = true;
        };
        secretFiles = lib.mkOption {
          description = "Secret name to fields for homepage to read from files. Each field supplies the placeholder of the same name.";
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          default = { };
        };
        envFrom = lib.mkOption {
          description = "Additional environment options to add to the homepage container";
          type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
          default = [ ];
        };
        widgets = lib.mkOption {
          description = "Information widgets to add to homepage, <TYPE> -> <SETTINGS>";
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = effects // {
                enable = lib.mkEnableOption "the widget";
                sort = lib.mkOption {
                  description = "Sorting key of the widget";
                  type = lib.types.int;
                  default = 100;
                };
                settings = lib.mkOption {
                  description = "Widget settings";
                  type = lib.types.attrsOf lib.types.anything;
                  default = { };
                };
              };
            }
          );
          default = { };
        };
        services = lib.mkOption {
          description = "Services to add to homepage. The structure is <SECTION>.<NAME>.{SETTINGS}";
          type = lib.types.attrsOf (
            lib.types.attrsOf (
              lib.types.submodule {
                options = effects // {
                  enable = lib.mkEnableOption "the service";
                  sort = lib.mkOption {
                    description = "Sorting key of the service";
                    type = lib.types.int;
                    default = 100;
                  };
                  description = lib.mkOption {
                    description = "Description of the service";
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  href = lib.mkOption {
                    description = "Link to the service";
                    type = lib.types.str;
                  };
                  icon = lib.mkOption {
                    description = "Reference to an icon";
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  widgets = lib.mkOption {
                    description = "Widget configurations";
                    type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
                    default = [ ];
                  };
                };
              }
            )
          );
          default = { };
        };
        bookmarks = lib.mkOption {
          description = "Bookmarks to add to homepage. The structure is <SECTION>.<NAME>.{SETTINGS}";
          type = lib.types.attrsOf (
            lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  enable = lib.mkEnableOption "the bookmark";
                  description = lib.mkOption {
                    description = "Description of the link";
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  href = lib.mkOption {
                    description = "Link for the bookmark";
                    type = lib.types.str;
                  };
                  icon = lib.mkOption {
                    description = "Reference to an icon";
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                };
              }
            )
          );
          default = { };
        };
      };
    };
}
