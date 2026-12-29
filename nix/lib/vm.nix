{ self, lib }:
{
  node = {
    imports = [ self.lib.checks.fixture ];
    networking.hostName = lib.mkForce "node";
    homelab.k3s.dataDir = "/var/lib/k3s";
    systemd.tmpfiles.rules = [ "d /var/lib/k3s 0700 root root -" ];
    # k3s waits for a default route even on the isolated VM network.
    networking.defaultGateway = {
      address = "192.168.1.254";
      interface = "eth1";
    };
    virtualisation = {
      memorySize = lib.mkDefault 4096;
      cores = lib.mkDefault 4;
      diskSize = lib.mkDefault 8192;
    };
  };

  bundled = {
    imports = [ self.lib.vm.node ];
    homelab.k3s.bundledNetworking = true;
    setup-secrets = {
      enable = true;
      autoSetup = true;
    };
  };

  # CI enumerates nixosTests. Keep the individual cases outside it so the suite boots once.
  suite =
    {
      pkgs,
      name,
      cases,
      prelude ? [ ./ready.py ],
      ...
    }@args:
    let
      run =
        testName: files:
        pkgs.testers.runNixOSTest (
          removeAttrs args [
            "pkgs"
            "cases"
            "prelude"
          ]
          // {
            name = testName;
            testScript = lib.concatMapStringsSep "\n" builtins.readFile (prelude ++ files);
          }
        );
    in
    {
      nixosTests.${name} = run name (lib.concatMap (c: c.files) cases);
      testCases.${name} = lib.listToAttrs (
        map (c: lib.nameValuePair c.name (run "${name}-${c.name}" c.files)) cases
      );
    };
}
