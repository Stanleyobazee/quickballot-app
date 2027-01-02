#!/usr/bin/env bash
# scripts/install-monitoring.sh
# Installs or updates the monitoring stack in the current kubectl context. Safe
# to run repeatedly. It does not touch the quickballot namespace.
#
# Requires: kubectl, helm, openssl; a cluster that is running and reachable.
# The Grafana admin password is generated once, stored only in a Kubernetes
# Secret and never printed or passed on a command line.
set -euo pipefail

NAMESPACE=monitoring
RELEASE=kube-prometheus-stack
CHART_VERSION=97.3.1
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

for tool in kubectl helm openssl; do
  command -v "$tool" >/dev/null || { echo "Error: $tool is required." >&2; exit 1; }
done

echo "==> Using kubectl context: $(kubectl config current-context)"
kubectl get --raw /readyz >/dev/null 2>&1 || {
  echo "Error: the cluster is not reachable. Is it running, and is your address in the endpoint allow-list?" >&2
  exit 1
}

echo "==> Creating the namespace if missing"
kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"

echo "==> Creating the Grafana admin secret if missing"
if kubectl -n "$NAMESPACE" get secret grafana-admin >/dev/null 2>&1; then
  echo "Secret grafana-admin already exists; keeping it."
else
  # The env file comes from a process substitution so the password stays out of
  # the argument list and off disk.
  kubectl -n "$NAMESPACE" create secret generic grafana-admin \
    --from-env-file=<(printf 'admin-user=admin\nadmin-password=%s\n' "$(openssl rand -hex 24)")
fi

echo "==> Installing the chart"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
helm repo update prometheus-community >/dev/null
helm upgrade --install "$RELEASE" prometheus-community/kube-prometheus-stack \
  --namespace "$NAMESPACE" \
  --version "$CHART_VERSION" \
  --values "$ROOT/monitoring/values.yaml" \
  --wait --timeout 10m

echo "==> Applying the alert rules"
kubectl apply -f "$ROOT/monitoring/alert-rules.yaml"

echo "==> Waiting for rollouts"
for deployment in operator grafana kube-state-metrics; do
  kubectl -n "$NAMESPACE" rollout status "deployment/$RELEASE-$deployment" --timeout=300s
done
kubectl -n "$NAMESPACE" rollout status "daemonset/$RELEASE-prometheus-node-exporter" --timeout=300s
# The operator creates the Prometheus StatefulSet after the chart is installed.
for _ in $(seq 1 30); do
  kubectl -n "$NAMESPACE" get "statefulset/prometheus-$RELEASE-prometheus" >/dev/null 2>&1 && break
  sleep 5
done
kubectl -n "$NAMESPACE" rollout status "statefulset/prometheus-$RELEASE-prometheus" --timeout=300s

echo
echo "==> Done. Nothing is public. Reach the tools with a port-forward:"
echo "    Grafana:    kubectl -n $NAMESPACE port-forward svc/$RELEASE-grafana 3000:80"
echo "                http://localhost:3000, user admin, password from:"
echo "                kubectl -n $NAMESPACE get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo"
echo "    Prometheus: kubectl -n $NAMESPACE port-forward svc/$RELEASE-prometheus 9090:9090"
echo "                http://localhost:9090/alerts"
