with subtest("homepage: credentials can arrive and rotate without replacing the pod"):
    hp = f"{kubectl} -n homepage"
    node.wait_until_succeeds(f"{hp} rollout status deploy/homepage --timeout=10s", timeout=300)
    service = node.succeed(f"{hp} get svc homepage -o jsonpath='{{.spec.clusterIP}}'").strip()
    identity = f"{hp} get pods -l app.kubernetes.io/name=homepage -o jsonpath='{{.items[*].status.containerStatuses[*].containerID}}'"
    original = node.succeed(identity).strip()
    assert original
    # The fixture puts a synthetic value in the description so the real service renderer observes each change.
    services = f"curl -fsS -H 'Host: example.org' http://{service}:3000/api/services"
    node.wait_until_succeeds(f"{services} | grep -q 'rotation-test'", timeout=120)
    for value in ("initial-marker", "rotated-marker"):
        node.succeed(
            f"{hp} create secret generic rotation --from-literal=HOMEPAGE_VAR_TEST={value} "
            f"--dry-run=client -o yaml | {hp} apply -f -"
        )
        # Trigger the kubelet sync instead of spending up to a minute per change on its timer.
        node.succeed(f"{hp} annotate pods -l app.kubernetes.io/name=homepage refresh={value} --overwrite")
        node.wait_until_succeeds(f"{services} | grep -q {value}", timeout=120)
    assert node.succeed(identity).strip() == original
