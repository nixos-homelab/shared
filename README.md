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

A host imports the runner `k3s`, `cert-manager` and the features it
runs, and sets what every host of the homelab needs, here with
placeholder values:

```nix
{ inputs, ... }:
{
  imports = [
    inputs.homelab-shared.nixosModules.k3s
    inputs.homelab-shared.nixosModules.cert-manager
  ];
  homelab.workloads = {
    domain = "example.org";
    gatewayClassName = "cilium";
  };
  homelab.cert-manager =
    let
      webhook-config = {
        provider = "cloudflare";
        secretName = "dns-credentials";
      };
    in
    {
      acme-staging-issuer = { inherit webhook-config; };
      acme-production-issuer = { inherit webhook-config; };
    };
}
```

- `homelab.workloads.domain`: the domain the hostnames of workloads end
  in.
- `homelab.workloads.gatewayClassName`: the class of the Gateways, from
  the module that implements the Gateway API (`cilium` of
  [nixos-homelab-networking](https://github.com/nixos-homelab/networking)).
- `homelab.cert-manager.acme-{staging,production}-issuer.webhook-config`:
  the [libdns](https://github.com/libdns) provider that solves the DNS-01
  challenges of each issuer, and the Secret in the namespace
  `cert-manager` with its credentials.

k3s keeps its state in `homelab.k3s.dataDir`, by default
`/var/lib/rancher/k3s`. A new host gets its certificates from the
staging issuer of Let's Encrypt, which browsers do not trust and which
has room for the retries of a first setup. Once they issue, set
`homelab.workloads.acmeProvider = "letsencrypt-production";`.

A host that runs k8sss adds a user in `wheel` with a `uid` and an SSH
key without options, which k8sss makes an admin of the cluster:

```nix
{ inputs, ... }:
{
  imports = [ inputs.homelab-shared.nixosModules.k8sss ];
  users.users.admin = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN+kj02ez01d/NBAbS3ybonaf76LMymdbEblV9pHEwZj admin@example.org"
    ];
  };
}
```

Importing a module turns its workload on; `homelab.<name>.enable = false` turns it off.

## Checks and the dev cluster

`nix flake check` in a homelab repo runs the fast checks: the manifests
against their schemas, the log parsers, the queries, and the workloads
with the contracts of the providers they write to (homepage, Alloy,
Grafana, Loki, Mimir) and none of the implementations of other repos
(`without-providers`), and each workload with only `k3s` and the host
module of the setup (`alone`). The NixOS VM tests
are in `nixosTests` (`nix build .#nixosTests.<name>`). CI runs each suite once
and remembers the exact VM derivations that passed on main. A manual rerun
bypasses that lookup.

For a single case, `nix build -L --no-link .#testCases.k3s.metrics` boots the
same node and runs the readiness checks and the metrics case. The other
cases are `lifecycle` (pruning, reboot and image import), `secrets` and
`homepage` (credential rotation while the dashboard is serving).
`lib.vm.suite` assembles the full script in the order of its cases. Each
case must also work with just the prelude on a fresh machine.

The CI of a homelab repo can call three reusable workflows of this repo:
`.github/workflows/reusable-check.yaml` (the flake check, and with
`vm-tests: true` the VM tests), `.github/workflows/reusable-auto-merge.yaml`
(auto-merge of pull requests from Dependabot, given `AUTOMERGE_TOKEN`) and
`.github/workflows/reusable-lock-images.yaml` (the image and source locks
committed to a Dependabot branch, given `LOCK_IMAGES_TOKEN`).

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
  sets (kubeconfig, unit, Kubernetes version). A host with manifests to
  apply and no runner fails to evaluate.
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
  workloads homepage has to reach and the Secrets it reads. Use
  `homelab.homepage.secretFiles` for fields another writer provides
  (for example the Ghostfolio token). Use the field name as the
  placeholder, e.g. `{{HOMEPAGE_VAR_PLEX_API_KEY}}`. Homepage reads them
  from files as Kubernetes projects updates, even when a Secret arrives
  after startup. `homelab.homepage.present` is read-only. The contract
  imports nothing of the cluster, so a module can add an entry whether
  or not the host runs homepage.
- **cert-manager**: cert-manager plus a LibDNS ACME webhook, for
  automated TLS certificates.
- **k8sss**: deploys [k8sss](https://github.com/andsens/k8sss) for
  SSH-key-based `kubectl` access.
