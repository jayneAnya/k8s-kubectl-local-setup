#!/usr/bin/env bash
# Quick health check of the deployed app: objects, endpoints, an in-cluster request,
# the Secret-protected /admin endpoint, the HPA and the RBAC rules.
set -euo pipefail
cd "$(dirname "$0")/.."
kubectl get all -n k8s-lab -o wide
kubectl get configmaps,secrets,serviceaccounts,roles,rolebindings -n k8s-lab
kubectl get endpointslices -n k8s-lab
kubectl run curl-check -n k8s-lab --rm -i --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --command -- sh -c 'sleep 2; for i in 1 2 3; do curl -s http://web.k8s-lab.svc.cluster.local; done'

echo "--- Secret: /admin must refuse anonymous requests and accept the Secret's credentials"
kubectl apply -f manifests/checks/secret-env-client.yaml >/dev/null
kubectl wait -n k8s-lab --for=jsonpath='{.status.phase}'=Succeeded pod/secret-env-client --timeout=90s >/dev/null
kubectl logs -n k8s-lab secret-env-client
kubectl delete -f manifests/checks/secret-env-client.yaml >/dev/null

echo "--- RBAC (expected: yes, no, no)"
SA=system:serviceaccount:k8s-lab:lab-viewer
for check in "get pods -n k8s-lab" "get secrets -n k8s-lab" "get pods -n kube-system"; do
  printf '%-30s %s\n' "lab-viewer: $check" "$(kubectl auth can-i $check --as=$SA || true)"
done
