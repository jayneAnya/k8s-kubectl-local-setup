#!/usr/bin/env bash
# Remove the lab. Pass --delete-cluster to also delete the minikube profile.
set -euo pipefail
kubectl delete namespace k8s-lab --ignore-not-found
if [[ "${1:-}" == "--delete-cluster" ]]; then
  minikube delete -p k8s-learning
else
  echo "Namespace removed. Stop the cluster with: minikube stop -p k8s-learning"
fi
