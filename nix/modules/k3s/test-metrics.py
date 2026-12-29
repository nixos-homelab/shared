with subtest("k3s: its bundled metrics-server answers the metrics API"):
    node.succeed(
        f"{kubectl} -n kube-system get deploy metrics-server -o jsonpath='{{.spec.template.spec.containers[0].image}}'"
        " | grep -q rancher/mirrored-metrics-server"
    )
    try:
        node.wait_until_succeeds(f"{kubectl} -n kube-system rollout status deploy/metrics-server --timeout=10s", timeout=300)
        node.wait_until_succeeds(f"{kubectl} top node", timeout=300)
    except Exception:
        node.execute(f"{kubectl} get pods -A -o wide >&2; {kubectl} get apiservice v1beta1.metrics.k8s.io -o yaml >&2")
        node.execute(f"{kubectl} -n kube-system logs deploy/metrics-server --tail=40 >&2")
        raise
    node.wait_until_succeeds(f"{kubectl} top pod -n kube-system", timeout=120)
