# Monitoring

Prometheus and Grafana for the QuickBallot cluster, installed separately from the
application. `scripts/deploy-k8s.sh` and `scripts/teardown-k8s.sh` do not use it.

## What is installed

The Helm chart `prometheus-community/kube-prometheus-stack`, pinned to one version in
`scripts/install-monitoring.sh`, in the namespace `monitoring`:

- Prometheus with the Prometheus Operator, kube-state-metrics and a node exporter on each node
- Grafana with the default Kubernetes dashboards
- The chart's default alert rules, minus the ones for components that EKS does not expose
  (etcd, scheduler, controller manager, kube-proxy) and the always-firing or single-node
  ones listed in `values.yaml`
- Four rules for the `quickballot` namespace in `alert-rules.yaml`: a pod restarting
  repeatedly, a Deployment with no available replicas, node memory above 85% and a pod
  not ready for 5 minutes

There is no Alertmanager, so alerts are visible in Prometheus only.

## Install

```bash
scripts/install-monitoring.sh
```

It is safe to run again. It creates the `grafana-admin` Secret only if it is missing and
prints the commands below. It needs the cluster to be running and your address to be in
the cluster endpoint allow-list.

## Grafana and Prometheus

Both are ClusterIP Services with no Ingress and no load balancer. They are not public on
purpose: Grafana holds the cluster's metrics, and a public login page needs TLS and a
stronger login than this setup has. Use a port-forward:

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

Open <http://localhost:3000> and log in as `admin`. The password was generated at
install time and exists only in that Secret.

To see alerts:

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
```

Open <http://localhost:9090/alerts>.

## Trade-offs

- **Retention is 6 hours and nothing is persistent.** Prometheus and Grafana use
  `emptyDir` volumes. Restarting a pod loses its data, and Grafana settings that are not
  in the chart are lost. This keeps the cost and the load on the two nodes low.
- **The `KubeCPUOvercommit` and `KubeMemoryOvercommit` rules are off.** Blue-green keeps
  both colours running, so requests exceed one node's capacity by design.
- **The deployment alert ignores Deployments scaled to zero,** which is how the idle
  colour normally looks. kube-state-metrics does not expose Service selectors, so the
  rule cannot follow the live colour. A scaled-up colour that is not available, for
  example after a failed release, does alert.
- **Upgrading the chart does not update the CRDs.** On a chart version change, apply the
  new CRDs by hand first.

## Remove

```bash
helm -n monitoring uninstall kube-prometheus-stack
kubectl delete namespace monitoring
```

The chart's CRDs stay in the cluster. They are removed with the cluster.
