# Who may reach the pods of an instance, as CNI-neutral intent: the ports of the pods by name, each with the sources
# that may reach it. The module of the CNI turns `portSources` into policies for every submodule with the feature
# `pod-policy` through `submodules.defaults`; without one there are none.
{
  lib,
  name,
  args,
  config,
  ...
}:
let
  inherit (lib) mkOption types;
  port = types.coercedTo types.port (containerPort: { inherit containerPort; }) (
    types.submodule {
      options = {
        containerPort = mkOption {
          description = "Port the pod listens on";
          type = types.port;
        };
        protocol = mkOption {
          description = "Protocol of the port, TCP when unset";
          type = types.nullOr (
            types.enum [
              "TCP"
              "UDP"
              "SCTP"
            ]
          );
          default = null;
        };
        from = mkOption {
          description = ''
            Who may reach the port: `pods` (pods labeled `cluster.local/<name>-egress: allow`, from any namespace),
            `apiserver` (the Kubernetes API server, as it calls admission webhooks and API services), `gateway` (the
            Gateways of the cluster), `all` (any source, in or outside the cluster), or the name of a CIDR group the
            CNI module knows, such as `local-lan`. Nobody when empty.
          '';
          type = types.listOf types.str;
          default = [ "pods" ];
        };
      };
    }
  );
in
{
  options = {
    submodule.args.ports = mkOption {
      description = "Ports of the pod by name: a port number, or `containerPort`, `protocol` and `from`.";
      type = types.attrsOf port;
      default = { };
      example = {
        web = 3000;
        dns = {
          containerPort = 53;
          protocol = "UDP";
          from = [
            "pods"
            "local-lan"
          ];
        };
      };
    };
    policySelector = mkOption {
      description = "Labels of the pods the policies are about.";
      type = types.attrsOf types.str;
      default."app.kubernetes.io/name" = name;
      defaultText = lib.literalExpression ''{ "app.kubernetes.io/name" = name; }'';
      internal = true;
    };
    gatewayPort = mkOption {
      description = "Container port a Gateway of the instance routes to.";
      type = types.nullOr types.port;
      default = null;
      internal = true;
    };
    portSources = mkOption {
      description = "The sources of each of `ports`: its `from`, and `gateway` on the `gatewayPort`.";
      type = types.attrsOf (types.listOf types.str);
      internal = true;
    };
  };
  config = {
    # Lets the CNI module single out the submodules with policy intent
    _m.features = [ "pod-policy" ];
    portSources = lib.mapAttrs (
      _: p: lib.unique (p.from ++ lib.optional (p.containerPort == config.gatewayPort) "gateway")
    ) args.ports;
  };
}
