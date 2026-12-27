#!/usr/bin/env bash
# Create (or rotate) the web-admin Secret directly in the cluster, so no password is ever
# written to a file that git tracks.
#
#   ./scripts/create-secret.sh                    # generate a random password
#   ADMIN_PASSWORD='...' ./scripts/create-secret.sh   # or supply your own
#
# The password is saved to .local/web-admin-password (git-ignored, mode 600) so you can use it.
# See manifests/examples/web-admin-secret.example.yaml for what the resulting object looks like.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=k8s-lab
USERNAME=${ADMIN_USER:-admin}
PASSWORD=${ADMIN_PASSWORD:-$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)}
HTPASSWD="$USERNAME:$(openssl passwd -apr1 "$PASSWORD")"   # hashed with a random salt

# --dry-run=client -o yaml | kubectl apply  ->  creates the Secret, or updates it if it exists
kubectl create secret generic web-admin -n "$NS" \
  --from-literal=username="$USERNAME" \
  --from-literal=password="$PASSWORD" \
  --from-literal=htpasswd="$HTPASSWD" \
  --dry-run=client -o yaml | kubectl apply -f -

mkdir -p .local && umask 077 && printf '%s\n' "$PASSWORD" > .local/web-admin-password
echo "Secret web-admin applied. Password saved to .local/web-admin-password (not committed)."

# Pods read the mounted file on start; restart them if the Deployment already exists.
if kubectl get deployment web -n "$NS" >/dev/null 2>&1; then
  kubectl rollout restart deployment/web -n "$NS"
  kubectl rollout status deployment/web -n "$NS" --timeout=120s
fi
