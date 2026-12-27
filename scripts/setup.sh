#!/usr/bin/env bash
# Start the lab cluster and deploy everything in manifests/ in dependency order.
set -euo pipefail
PROFILE=k8s-learning
cd "$(dirname "$0")/.."

docker info >/dev/null 2>&1 || { echo "Docker is not reachable. Start Docker Desktop (WSL integration on) first." >&2; exit 1; }

if ! minikube -p "$PROFILE" status >/dev/null 2>&1; then
  minikube start -p "$PROFILE" --driver=docker --cpus=2 --memory=3072
fi
minikube -p "$PROFILE" addons enable metrics-server >/dev/null
kubectl config use-context "$PROFILE"

kubectl apply -f manifests/00-namespace.yaml        # namespace must exist before anything inside it
kubectl apply -f manifests/06-limitrange-quota.yaml # guardrails before workloads
kubectl apply -f manifests/09-rbac.yaml             # ServiceAccounts must exist before Pods that use them
kubectl apply -f manifests/02-configmap.yaml       # config before the Pods that use it
./scripts/create-secret.sh                        # web-admin Secret with a random password (never in git)
kubectl apply -f manifests/01-pod.yaml -f manifests/03-deployment.yaml
kubectl apply -f manifests/04-service-clusterip.yaml -f manifests/05-service-nodeport.yaml
kubectl apply -f manifests/08-hpa.yaml                # autoscale web on CPU/memory
kubectl rollout status deployment/web -n k8s-lab --timeout=120s
kubectl get all -n k8s-lab
echo
echo "External URL (keep this command running):  minikube -p $PROFILE service web-nodeport -n k8s-lab --url"
