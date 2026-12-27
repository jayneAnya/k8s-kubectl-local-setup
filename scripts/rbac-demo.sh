#!/usr/bin/env bash
# RBAC demo: apply the RBAC manifest, test each identity with kubectl auth can-i and a real
# short-lived token, and record the results to output/10-rbac.txt.
cd "$(dirname "$0")/.."
out=output/10-rbac.txt
run(){ echo "\$ $*"; eval "$@" 2>&1 | grep -v '^Warning: version difference'; echo; }
V=system:serviceaccount:k8s-lab:lab-viewer
D=system:serviceaccount:k8s-lab:lab-deployer
can(){ printf '%-14s %-46s %s\n' "$1" "$2 ${3:-}" "$(kubectl auth can-i $2 ${3:-} -n ${4:-k8s-lab} --as=system:serviceaccount:k8s-lab:$1 2>/dev/null)"; }
{
echo "# Task: RBAC and namespace isolation ($(date -u +%F))"; echo
run kubectl apply -f manifests/09-rbac.yaml -f manifests/03-deployment.yaml
run kubectl rollout status deployment/web -n k8s-lab --timeout=120s
run kubectl get serviceaccounts,roles,rolebindings -n k8s-lab
run kubectl describe role viewer -n k8s-lab
run kubectl describe rolebinding lab-viewer-binding -n k8s-lab

echo "# Permission matrix (kubectl auth can-i ... --as=system:serviceaccount:k8s-lab:<sa>)"
printf '%-14s %-46s %s\n' IDENTITY "VERB RESOURCE" ALLOWED
for sa in lab-viewer lab-deployer; do
  can $sa get pods; can $sa get pods/log; can $sa delete pods; can $sa get secrets; can $sa list secrets
  can $sa patch deployments; can $sa create horizontalpodautoscalers.autoscaling; can $sa create rolebindings.rbac.authorization.k8s.io
  printf '%-14s %-46s %s\n' $sa "get pods (namespace kube-system)" "$(kubectl auth can-i get pods -n kube-system --as=system:serviceaccount:k8s-lab:$sa 2>/dev/null)"
  printf '%-14s %-46s %s\n' $sa "get pods (namespace default)" "$(kubectl auth can-i get pods -n default --as=system:serviceaccount:k8s-lab:$sa 2>/dev/null)"
  printf '%-14s %-46s %s\n' $sa "list nodes (cluster-scoped)" "$(kubectl auth can-i list nodes --as=system:serviceaccount:k8s-lab:$sa 2>/dev/null)"
done
printf '%-14s %-46s %s\n' web "get pods (no Role bound)" "$(kubectl auth can-i get pods -n k8s-lab --as=system:serviceaccount:k8s-lab:web 2>/dev/null)"
echo

echo "# Real requests authenticated only by a short-lived lab-viewer token (no --as impersonation)."
echo "# A throwaway kubeconfig holds just the API server, its CA and the token (token not printed):"
echo '$ TOKEN=$(kubectl create token lab-viewer -n k8s-lab --duration=10m)'
TOKEN=$(kubectl create token lab-viewer -n k8s-lab --duration=10m 2>/dev/null)
KCFG=$(mktemp)
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CA=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.certificate-authority}')
KUBECONFIG=$KCFG kubectl config set-cluster lab --server="$SERVER" --certificate-authority="$CA" >/dev/null
KUBECONFIG=$KCFG kubectl config set-credentials lab-viewer --token="$TOKEN" >/dev/null
KUBECONFIG=$KCFG kubectl config set-context lab-viewer --cluster=lab --user=lab-viewer >/dev/null
KUBECONFIG=$KCFG kubectl config use-context lab-viewer >/dev/null
TK(){ KUBECONFIG=$KCFG kubectl "$@" 2>&1 | grep -v '^Warning: version difference'; }
echo '$ kubectl --kubeconfig=<lab-viewer token only> auth whoami'; TK auth whoami; echo
echo '$ kubectl --kubeconfig=<lab-viewer token only> get pods -n k8s-lab'; TK get pods -n k8s-lab; echo
echo '$ kubectl --kubeconfig=<lab-viewer token only> logs -n k8s-lab hello-pod --tail=2'; TK logs -n k8s-lab hello-pod --tail=2; echo
echo '$ kubectl --kubeconfig=<lab-viewer token only> get secrets -n k8s-lab'; TK get secrets -n k8s-lab; echo
echo '$ kubectl --kubeconfig=<lab-viewer token only> get pods -n kube-system'; TK get pods -n kube-system; echo
echo '$ kubectl --kubeconfig=<lab-viewer token only> delete pod -n k8s-lab hello-pod'; TK delete pod -n k8s-lab hello-pod; echo
rm -f "$KCFG"

echo "# lab-deployer can roll out but not escalate:"
run kubectl rollout restart deployment/web -n k8s-lab --as=$D
run kubectl rollout status deployment/web -n k8s-lab --timeout=120s
run kubectl create rolebinding sneaky --role=viewer --serviceaccount=k8s-lab:lab-deployer -n k8s-lab --as=$D
run kubectl get secret web-admin -n k8s-lab --as=$D

echo "# The web Pods run as the 'web' ServiceAccount with no API token mounted:"
POD=$(kubectl get pod -n k8s-lab -l app=web --no-headers -o custom-columns=N:.metadata.name,D:.metadata.deletionTimestamp 2>/dev/null | awk '$2=="<none>"{print $1; exit}')
run "kubectl get pod $POD -n k8s-lab -o jsonpath='serviceAccountName={.spec.serviceAccountName} automountServiceAccountToken={.spec.automountServiceAccountToken}'; echo"
run kubectl exec -n k8s-lab $POD -- ls /var/run/secrets/kubernetes.io/serviceaccount
} > $out
echo done
