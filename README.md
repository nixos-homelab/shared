# nixos-homelab-shared

Every other `nixos-homelab-*` repo takes this one as an input and builds
on its `cluster` module, the facts of the cluster, with a runner that
runs it: the `k3s` module, enabled. It also
provides shared services used across those repos: a dashboard, TLS, and
SSH-key access to the cluster. Databases and storage are in
[nixos-homelab-storage](https://github.com/nixos-homelab/storage).

See [the kubenix docs](https://nixos-homelab.github.io/shared/kubenix/)
for the typed resources and submodules of `homelab.kubernetes`, and
[the documentation](https://nixos-homelab.github.io/shared/), under Options, for the full list of module options.

## Setup

```nix
{
  inputs = {
    ...
    homelab-shared = {
      url = "github:nixos-homelab/shared";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ...
  };
}
```

```nix
{ inputs, ... }:
{
  imports = [ inputs.homelab-shared.nixosModules.k3s ];
}
```

Importing a module turns its workload on; `homelab.<name>.enable = false` turns it off.

## Checks and the dev cluster

`nix flake check` in a homelab repo runs the fast checks: the manifests
against their schemas, the log parsers, the queries, and the workloads
with the contracts of the providers they write to (homepage, Alloy,
Grafana, Loki, Mimir) and none of the implementations of other repos
(`without-providers`). The NixOS VM tests
are in `nixosTests` (`nix build .#nixosTests.<name>`) and run in CI.

To work on a module with real pods, `dev-cluster` runs k3s unprivileged,
in nested namespaces, with a test's payload loaded the way its node gets
it:

```console
$ nix run github:nixos-homelab/shared#dev-cluster -- start
$ nix run github:nixos-homelab/shared#dev-cluster -- load .#nixosTests.monitoring
$ nix run github:nixos-homelab/shared#dev-cluster -- kubectl get pods -A
$ nix run github:nixos-homelab/shared#dev-cluster -- stop
```

`load` puts the test node's manifests and image archives where k3s picks
them up, and runs its setup-secrets for the cluster group. It needs a
writable cgroup2 with the cpuset controller and subordinate ids; the
cluster reaches no registry, so every image comes from Nix. It is not a
gate: the VM tests are.

## Modules

- **cluster**: the shared `homelab.cluster.*` options every other module
  in this ecosystem builds on, whichever runner runs the cluster: IP
  families, pod/service CIDRs, debug tools, backup aggregation, the
  images to preload and the manifests to apply, and the facts the runner
  sets (kubeconfig, unit, Kubernetes version).
- **k3s**: runs the cluster on [k3s](https://k3s.io) (`homelab.k3s`): it
  imports `cluster`, preloads its images (each once, so a boot or deploy
  imports only the images that changed), applies its manifests, removes
  the manifests a deploy dropped along with their objects, and drains the
  node at shutdown.
- **workloads**: the settings every workload shares (`homelab.workloads`:
  domain, gateway class, ACME issuer, pod user and group) and kubenix
  configuration in `homelab.kubernetes`, with the `workload` submodule --
  see [the kubenix docs](https://nixos-homelab.github.io/shared/kubenix/).
  `cluster` imports it and hands what it holds to the runner.
- **homepage**: the [homepage](https://gethomepage.dev) dashboard
  (`homelab.homepage`). It imports `homepage-contract` and turns the
  enabled entries into the configuration of homepage, its egress and the
  secrets setup-secrets writes for it.
- **homepage-contract**: the options other modules write their entries
  to (`homelab.homepage.{services,widgets,bookmarks}`), each with the
  workloads homepage has to reach and the secrets it reads;
  `homelab.homepage.envFrom` for Secrets homepage loads that the writer
  provides itself; and the read-only `homelab.homepage.present`. It
  imports nothing of the cluster, so a module can add an entry whether
  or not the host runs homepage.
- **cert-manager**: cert-manager plus a LibDNS ACME webhook, for
  automated TLS certificates.
- **k8sss**: deploys [k8sss](https://github.com/andsens/k8sss) for
  SSH-key-based `kubectl` access.
