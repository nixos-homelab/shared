with subtest("setup-secrets: the cluster group stores after k3s, runs again when k3s restarts, skipping the unchanged"):
    def count(line):
        return int(node.succeed(f"journalctl -b -o cat -u setup-secrets@cluster | grep -c '^{line}$' || true").strip())
    password = f"{kubectl} -n default get secret setup-secrets-test -o jsonpath='{{.data.password}}'"
    node.wait_until_succeeds(password, timeout=300)
    value, unchanged = node.succeed(password), count("Test Secret: Unchanged")
    node.succeed("systemctl restart k3s.service")
    # The Secret's resourceVersion is what it was after the store, so the destination is skipped
    # The count runs in the shell, at every try
    node.wait_until_succeeds(
        f"test $(journalctl -b -o cat -u setup-secrets@cluster | grep -c '^Test Secret: Unchanged$') -gt {unchanged}",
        timeout=300,
    )
    node.wait_until_succeeds("systemctl is-active setup-secrets@cluster.service", timeout=300)
    assert node.succeed(password) == value, "the restart replaced the stored value"

with subtest("setup-secrets: a deleted Secret is stored again, restarting the workloads of its destination"):
    node.wait_until_succeeds(f"{kubectl} get --raw /readyz", timeout=300)
    stores = count("Test Secret: Storing")
    # Only the pod template matters, so an image that never pulls will do
    node.succeed(f"{kubectl} -n default create deployment restart-test --image=registry.invalid/none")
    restarted = f"{kubectl} -n default get deployment restart-test -o jsonpath='{{.spec.template.metadata.annotations.kubectl\\.kubernetes\\.io/restartedAt}}'"
    assert node.succeed(restarted) == "", "restarted before the Secret changed"
    node.succeed(f"{kubectl} -n default delete secret setup-secrets-test")
    node.succeed("systemctl restart setup-secrets@cluster.service")
    node.wait_until_succeeds(password, timeout=120)
    assert count("Test Secret: Storing") > stores, node.succeed("journalctl -b -o cat -u setup-secrets@cluster")
    assert node.succeed(restarted) != "", "the store didn't restart the Deployment"
