#!/usr/bin/env bash
# Spin up the full demo locally: kind + ArgoCD + kube-prometheus-stack.
set -Eeuo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-gitops-demo}"
ARGOCD_VERSION="${ARGOCD_VERSION:-v2.13.2}"
KPS_VERSION="${KPS_VERSION:-65.5.1}"
APP_IMAGE="ghcr.io/codewithmmui/gitops-platform-demo"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

info() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN: %s\033[0m\n' "$*"; }
trap 'warn "local-up failed at line $LINENO. Run scripts/local-down.sh to clean up."' ERR

for bin in docker kind kubectl helm; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "Missing required binary: $bin" >&2
    exit 1
  fi
done

if ! docker info >/dev/null 2>&1; then
  echo "Docker daemon is not reachable. Start Docker and retry." >&2
  exit 1
fi

info "Creating kind cluster '${CLUSTER_NAME}'"
if kind get clusters | grep -qx "${CLUSTER_NAME}"; then
  echo "Cluster already exists, reusing it."
else
  kind create cluster --name "${CLUSTER_NAME}" --wait 120s
fi
kubectl config use-context "kind-${CLUSTER_NAME}" >/dev/null

info "Building and loading the application image"
TAG="$(sed -n 's/^[[:space:]]*newTag:[[:space:]]*"\?\([^"]*\)"\?[[:space:]]*$/\1/p' \
  "${ROOT_DIR}/k8s/overlays/dev/kustomization.yaml" | head -n1)"
TAG="${TAG:-latest}"
docker build \
  --build-arg APP_VERSION="${TAG}" \
  --build-arg GIT_SHA="$(git -C "${ROOT_DIR}" rev-parse --short=7 HEAD 2>/dev/null || echo unknown)" \
  -t "${APP_IMAGE}:${TAG}" "${ROOT_DIR}/app"
kind load docker-image --name "${CLUSTER_NAME}" "${APP_IMAGE}:${TAG}"

info "Installing metrics-server (required by the HPA)"
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' \
  >/dev/null 2>&1 || true
kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s

info "Installing ArgoCD ${ARGOCD_VERSION}"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply --server-side --force-conflicts -n argocd \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deployment/argocd-server --timeout=300s

info "Registering the ArgoCD Application"
kubectl create namespace dev --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f "${ROOT_DIR}/argocd/application.yaml"
# Point the cluster at the locally loaded image so no GHCR package is required.
kubectl -n argocd patch application gitops-platform-demo-dev --type=merge -p "$(cat <<JSON
{"spec":{"source":{"kustomize":{"images":["${APP_IMAGE}=${APP_IMAGE}:${TAG}"]}}}}
JSON
)"

info "Installing kube-prometheus-stack ${KPS_VERSION}"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null
helm repo update >/dev/null
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring --create-namespace \
  --version "${KPS_VERSION}" \
  --set grafana.adminPassword=admin \
  --set prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues=false \
  --set prometheus.prometheusSpec.podMonitorSelectorNilUsesHelmValues=false \
  --wait --timeout 10m

info "Wiring app metrics into Prometheus"
kubectl apply -f "${ROOT_DIR}/monitoring/servicemonitor.yaml"

info "Importing the Grafana dashboard"
kubectl create configmap items-api-dashboard -n monitoring \
  --from-file=items-api-overview.json="${ROOT_DIR}/monitoring/dashboard.json" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl label configmap items-api-dashboard -n monitoring grafana_dashboard=1 --overwrite

info "Waiting for ArgoCD to sync the application"
synced=false
for _ in $(seq 1 30); do
  if kubectl -n dev get deployment items-api >/dev/null 2>&1; then
    kubectl -n dev rollout status deployment/items-api --timeout=180s
    synced=true
    break
  fi
  sleep 5
done
if [ "${synced}" != true ]; then
  warn "ArgoCD has not created the dev Deployment yet."
  warn "Check the Application: kubectl -n argocd get application gitops-platform-demo-dev -o yaml"
fi

ARGOCD_PASSWORD="$(kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"

cat <<EOF

$(printf '\033[1;32mDemo is up.\033[0m')

ArgoCD UI
  kubectl -n argocd port-forward svc/argocd-server 8080:443
  URL:      https://localhost:8080  (user: admin)
  Password: ${ARGOCD_PASSWORD:-<run the kubectl command below>}
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d

Grafana
  kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
  URL:      http://localhost:3000  (user: admin / password: admin)
  Dashboard: "Items API - SLO Overview"

Prometheus
  kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090
  URL:      http://localhost:9090

Application
  kubectl -n dev port-forward svc/items-api 8081:80
  URL:      http://localhost:8081/health
  Generate traffic: for i in \$(seq 1 200); do curl -s localhost:8081/api/items >/dev/null; done

Teardown
  scripts/local-down.sh
EOF
