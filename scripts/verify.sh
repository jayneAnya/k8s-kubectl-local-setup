#!/usr/bin/env bash
# Quick health check of the deployed app: objects, endpoints, and an in-cluster request.
set -euo pipefail
kubectl get all -n k8s-lab -o wide
kubectl get endpointslices -n k8s-lab
kubectl run curl-check -n k8s-lab --rm -i --quiet --restart=Never --image=curlimages/curl:8.11.1 \
  --command -- sh -c 'sleep 2; for i in 1 2 3; do curl -s http://web.k8s-lab.svc.cluster.local; done'
