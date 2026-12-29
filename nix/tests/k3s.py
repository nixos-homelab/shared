kubectl = "k3s kubectl"

node.start()
node.wait_for_unit("k3s.service")

with subtest("k3s: the node comes up Ready on k3s' bundled network"):
    node.wait_until_succeeds(f"{kubectl} wait node node --for=condition=Ready --timeout=10s", timeout=600)
    node.wait_until_succeeds(f"{kubectl} -n kube-system rollout status deploy/coredns --timeout=10s", timeout=600)
