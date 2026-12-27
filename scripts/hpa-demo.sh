#!/usr/bin/env bash
# HPA demo: apply the HPA, generate load, and record the scale-up and scale-down timeline
# to output/09-hpa.txt. Takes about 12 minutes. Requires the metrics-server addon.
cd "$(dirname "$0")/.."
out=output/09-hpa.txt
K(){ kubectl "$@" 2>&1 | grep -v '^Warning: version difference'; }
snap(){ printf '%s  ' "$(date -u +%H:%M:%S)"; K get hpa web -n k8s-lab -o jsonpath='cpu {.status.currentMetrics[0].resource.current.averageUtilization}%/50%   memory {.status.currentMetrics[1].resource.current.averageUtilization}%/80%   replicas {.status.currentReplicas} -> desired {.status.desiredReplicas}{"\n"}'; }
# wait (unrecorded) until the HPA is back at its 3-replica baseline from any earlier run
until [ "$(kubectl get deploy web -n k8s-lab -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null)" = "3/3" ]; do sleep 10; done; sleep 20
{
echo "# Task: Horizontal Pod Autoscaler ($(date -u +%F))"; echo
echo '$ kubectl apply -f manifests/08-hpa.yaml'; K apply -f manifests/08-hpa.yaml; echo
echo '$ kubectl get hpa -n k8s-lab'; K get hpa -n k8s-lab; echo
echo '$ kubectl describe hpa web -n k8s-lab   (idle, before load)'; K describe hpa web -n k8s-lab; echo
echo '$ kubectl apply -f manifests/checks/load-generator.yaml   (ab: 30 keep-alive connections for 240 s)'; K apply -f manifests/checks/load-generator.yaml; echo
echo "# Timeline (UTC), sampled every 15 s. LOADGEN = load-generator Pod phase:"
top_done=0
for i in $(seq 1 44); do
  ph=$(kubectl get pod load-generator -n k8s-lab -o jsonpath='{.status.phase}' 2>/dev/null); ph=${ph:-deleted}
  printf 'LOADGEN %-9s ' "$ph"; snap
  if [ $top_done = 0 ] && [ $i = 12 ]; then top_done=1; TOP=$(K top pods -n k8s-lab -l app=web); DESC=$(K describe hpa web -n k8s-lab | sed -n '/^Metrics/,/^Conditions/p'); fi
  if [ -z "${LOGS:-}" ] && { [ "$ph" = Succeeded ] || [ "$ph" = Failed ]; }; then
    LOGS=$(K logs load-generator -n k8s-lab | grep -E "Complete requests|Failed requests|Requests per second|Time taken"); STATE=$(K get pod load-generator -n k8s-lab -o jsonpath='{.status.containerStatuses[0].state.terminated.reason} exitCode={.status.containerStatuses[0].state.terminated.exitCode}')
    K delete -f manifests/checks/load-generator.yaml --wait=false >/dev/null; echo "          --- load finished ($STATE), Pod deleted; scale-down: 60 s stabilization, then at most 1 Pod per 30 s ---"
  fi
  sleep 15
done
echo; echo '$ kubectl top pods -n k8s-lab -l app=web   (under load, ~3 min in)'; echo "$TOP"; echo
echo '$ kubectl describe hpa web -n k8s-lab   (under load)'; echo "$DESC"; echo
echo '$ kubectl logs load-generator -n k8s-lab | grep -E "Time taken|Complete requests|Failed requests|Requests per second"'; echo "$LOGS"
echo; echo '$ kubectl get events -n k8s-lab --field-selector involvedObject.kind=HorizontalPodAutoscaler'
K get events -n k8s-lab --field-selector involvedObject.kind=HorizontalPodAutoscaler
echo; echo '$ kubectl get hpa,deploy -n k8s-lab'; K get hpa,deploy -n k8s-lab
} > $out
echo done
