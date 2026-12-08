#!/usr/bin/env bash
# Remove every resource created by scripts/local-up.sh.
set -Eeuo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-gitops-demo}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

info() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if ! command -v kind >/dev/null 2>&1; then
  echo "kind is not installed; nothing to do." >&2
  exit 0
fi

if kind get clusters | grep -qx "${CLUSTER_NAME}"; then
  info "Deleting ArgoCD Application and namespaces"
  kubectl delete -f "${ROOT_DIR}/argocd/application.yaml" --ignore-not-found --wait=false || true
  kubectl delete namespace dev monitoring argocd --ignore-not-found --wait=false || true

  info "Deleting kind cluster '${CLUSTER_NAME}'"
  kind delete cluster --name "${CLUSTER_NAME}"
else
  echo "Cluster '${CLUSTER_NAME}' does not exist; skipping."
fi

info "Removing locally built image"
TAG="$(sed -n 's/^[[:space:]]*newTag:[[:space:]]*"\?\([^"]*\)"\?[[:space:]]*$/\1/p' \
  "${ROOT_DIR}/k8s/overlays/dev/kustomization.yaml" | head -n1)"
docker image rm "ghcr.io/codewithmmui/gitops-platform-demo:${TAG:-latest}" >/dev/null 2>&1 || true

echo "Done."
