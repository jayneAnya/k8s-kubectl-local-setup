# Local Kubernetes and kubectl setup: learning program

This project runs a local, single-node Kubernetes cluster with **minikube** on **WSL 2 + Docker Desktop**, managed entirely with `kubectl` and declarative YAML.

It covers:

- Pods, Deployments and Services
- configuration with ConfigMaps, and sensitive data with Secrets
- self-healing, manual scaling, rolling updates, and autoscaling with a HorizontalPodAutoscaler
- internal and external networking
- resource requests and limits, LimitRanges and ResourceQuotas
- RBAC: ServiceAccounts, Roles and RoleBindings for least-privilege namespace isolation
- six deliberately broken scenarios, plus six real problems from setup, each diagnosed and fixed

Every command output in [output/](output/) was captured from the real cluster on 2026-12-27.

## Deliverables

| Requirement | Where |
|---|---|
| Documentation of setup and tools | This README |
| Manifest files (Pods, Deployments, Services and more) | [manifests/](manifests/) |
| Verification (`kubectl get all`, etc.) | [output/](output/), especially [07-final-state-kubectl-get-all.txt](output/07-final-state-kubectl-get-all.txt) |
| Troubleshooting log | [troubleshooting/TROUBLESHOOTING.md](troubleshooting/TROUBLESHOOTING.md) |

```
k8s-kubectl-local-setup/
├── manifests/          # declarative config, applied with kubectl apply
│   └── checks/         # one-off test Pods (Secret client, HPA load generator), not part of the app
├── troubleshooting/    # TROUBLESHOOTING.md + broken/ manifests used for failure drills
├── output/             # captured terminal output for each task
└── scripts/            # setup.sh, verify.sh, cleanup.sh, hpa-demo.sh, rbac-demo.sh
```

---

## 1. Environment and tools (Task 1)

| Tool | Version | Role |
|---|---|---|
| Windows + WSL 2 (kernel 6.6.87.2) | — | Linux host, x86_64, 12 vCPU, 7 GiB RAM |
| Docker Desktop (engine) | 29.0.1 | Container runtime; also hosts the minikube node as a container |
| minikube | v1.38.1 | Local Kubernetes distribution (Docker driver) |
| Kubernetes (server) | v1.35.1 | Cluster version started by minikube |
| kubectl | v1.37.2 | CLI client |
| kind | v0.34 | Installed but not used for this lab; the existing kind cluster was left untouched |
| metrics-server addon | v0.8.1 | Supplies `kubectl top` data for the resource-management task |

**Why minikube?** Its `metrics-server` addon and its `minikube service` tunnel make the resource and NodePort tasks easy to see on a Windows/WSL machine. kind would work too, but it needs extra port-mapping config for NodePorts.

**Version skew note:** kubectl 1.37 talking to a 1.35 server is outside the supported ±1 minor-version skew, and kubectl prints a warning. Everything in this lab worked. For strict matching, use `minikube kubectl -- <args>`, which downloads a matching v1.35 client.

Captured output: [output/00-tool-versions.txt](output/00-tool-versions.txt)

## 2. Cluster initialization (Task 2)

```bash
# Docker Desktop must be running, with WSL integration enabled for this distro
minikube start -p k8s-learning --driver=docker --cpus=2 --memory=3072
minikube -p k8s-learning addons enable metrics-server

kubectl config current-context        # -> k8s-learning
kubectl cluster-info                  # control plane + CoreDNS endpoints
kubectl get nodes -o wide             # node Ready, v1.35.1
kubectl get pods -n kube-system       # etcd, apiserver, scheduler, controller-manager, coredns, kube-proxy
```

I used a dedicated profile (`-p k8s-learning`) so the lab is isolated from the machine's other `minikube` and `kind` clusters. All objects live in the `k8s-lab` namespace.

Captured output: [output/01-cluster-verification.txt](output/01-cluster-verification.txt)

**One-command reproduction:** `./scripts/setup.sh`, then `./scripts/verify.sh`.

## 3. Pod deployment (Task 3)

[manifests/01-pod.yaml](manifests/01-pod.yaml) defines a single `nginx:1.27-alpine` Pod with requests and limits.

```bash
kubectl apply -f manifests/01-pod.yaml
kubectl wait --for=condition=Ready pod/hello-pod -n k8s-lab
kubectl exec -n k8s-lab hello-pod -- nginx -v
kubectl delete pod hello-pod -n k8s-lab   # gone for good: no controller recreates it
```

**Takeaway:** a Pod is the smallest deployable unit, but on its own it is not self-healing.

Captured output: [output/02-pod-deployment.txt](output/02-pod-deployment.txt)

## 4. Deployment configuration (Task 4)

[manifests/03-deployment.yaml](manifests/03-deployment.yaml) declares:

- 3 replicas
- a `RollingUpdate` strategy with `maxUnavailable: 0`, so there is no downtime during updates
- readiness and liveness probes on `/healthz`
- CPU and memory requests and limits
- an nginx config template and environment variables from ConfigMaps, and an admin password file from a Secret (see [section 9](#9-configmaps-and-secrets)), so every response names the Pod that served it
- its own ServiceAccount, with no Kubernetes API token mounted (see [section 11](#11-rbac-and-namespace-isolation))

What I demonstrated:

| Action | Command | Result |
|---|---|---|
| Self-healing | `kubectl delete pod <web-pod>` | ReplicaSet created a replacement within seconds (3/3 kept) |
| Scale out and in | `kubectl scale deploy/web --replicas=5`, then back to `3` | 5 Pods Running, then 3 again |
| Rolling update | `kubectl set image deploy/web nginx=nginx:1.28-alpine` | New ReplicaSet rolled in one Pod at a time |
| Rollback | `kubectl rollout undo deploy/web` | Back to `nginx:1.27-alpine` (revision 3) |

Captured output: [output/03-deployment.txt](output/03-deployment.txt)

## 5. Service networking (Task 5)

| Manifest | Type | Purpose |
|---|---|---|
| [04-service-clusterip.yaml](manifests/04-service-clusterip.yaml) | ClusterIP | Stable internal IP and DNS name `web.k8s-lab.svc.cluster.local` |
| [05-service-nodeport.yaml](manifests/05-service-nodeport.yaml) | NodePort `30080` | External access |

```bash
# Internal: a temporary client Pod calls the Service by DNS name; responses rotate across Pods
kubectl run curl-client -n k8s-lab --rm -i --restart=Never --image=curlimages/curl:8.11.1 \
  --command -- sh -c 'for i in 1 2 3 4 5 6; do curl -s http://web.k8s-lab.svc.cluster.local; done'

# External, option 1: NodePort through minikube's tunnel (keep this command running)
minikube -p k8s-learning service web-nodeport -n k8s-lab --url    # -> http://127.0.0.1:<port>

# External, option 2: port-forward (8081, because 8080 is used by Jenkins on this machine)
kubectl port-forward -n k8s-lab svc/web 8081:80
curl localhost:8081
```

Sample output:

```
Hello from Kubernetes! Served by pod: web-7cf45c7745-tm4vl (env=lab, version=1.1.0)
Hello from Kubernetes! Served by pod: web-7cf45c7745-hgh56 (env=lab, version=1.1.0)
Hello from Kubernetes! Served by pod: web-7cf45c7745-zpc8j (env=lab, version=1.1.0)
```

Services find their Pods through **label selectors**. `kubectl get endpointslices` shows the 3 Pod IPs behind each Service, and only **Ready** Pods (those passing the readiness probe) are listed.

Captured output: [output/04-services.txt](output/04-services.txt)

## 6. Cluster inspection (Task 6)

| Command | Used for |
|---|---|
| `kubectl get all -n k8s-lab -o wide` | Overview of Pods, Services, Deployments and ReplicaSets, with IPs and nodes |
| `kubectl describe deploy/web`, `describe svc/web-nodeport` | Full spec, probes, limits, conditions, endpoints, events |
| `kubectl logs <pod>`, `kubectl logs -l app=web --prefix` | nginx access logs for one Pod, or for all replicas at once |
| `kubectl get events --sort-by=.lastTimestamp` | Timeline of scheduling, pulls, starts and kills |
| `kubectl top nodes` / `kubectl top pods` | Live CPU and memory use (metrics-server) |
| `kubectl get pods -o custom-columns=...` | Custom tables, such as QoS class and resources per Pod |

Final state, from [output/07-final-state-kubectl-get-all.txt](output/07-final-state-kubectl-get-all.txt) (old 0-replica ReplicaSets omitted here):

```
NAME                       READY   STATUS    RESTARTS   AGE   IP            NODE
pod/hello-pod              1/1     Running   0          59m   10.244.0.5    k8s-learning
pod/web-7cf45c7745-hgh56   1/1     Running   0          53s   10.244.0.58   k8s-learning
pod/web-7cf45c7745-tm4vl   1/1     Running   0          61s   10.244.0.56   k8s-learning
pod/web-7cf45c7745-zpc8j   1/1     Running   0          57s   10.244.0.57   k8s-learning

NAME                   TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
service/web            ClusterIP   10.107.36.115   <none>        80/TCP         57m
service/web-nodeport   NodePort    10.108.74.222   <none>        80:30080/TCP   57m

NAME                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/web   3/3     3            3           58m

NAME                             DESIRED   CURRENT   READY   AGE
replicaset.apps/web-7cf45c7745   3         3         3       61s

NAME                                      REFERENCE        TARGETS                        MINPODS   MAXPODS   REPLICAS
horizontalpodautoscaler.autoscaling/web   Deployment/web   cpu: 1%/50%, memory: 15%/80%   3         6         3
```

## 7. Resource troubleshooting (Task 7)

I caused six common failures on purpose: `ImagePullBackOff`, `CrashLoopBackOff`, `OOMKilled`, a Service with no endpoints, a `Pending` Pod that can't be scheduled, and a Pod rejected by quota. I diagnosed each with `get`, `describe`, `events` and `logs`, then fixed it. I also logged six real problems from setup: Docker Desktop not running, a dry-run ordering error, a port clash with Jenkins, an nginx auth bypass on the Secret-protected page, an HPA load generator that was itself OOMKilled, and a demo password committed to git (removed from history and rotated).

See **[troubleshooting/TROUBLESHOOTING.md](troubleshooting/TROUBLESHOOTING.md)** for the full log.

## 8. Resource management (Task 8)

**Per-container requests and limits** are set in every workload manifest.

- **Requests** are what the scheduler reserves on the node.
- **Limits** are the hard ceiling. A container over its CPU limit is *throttled*. A container over its memory limit is *OOMKilled*.

**Namespace guardrails** are in [06-limitrange-quota.yaml](manifests/06-limitrange-quota.yaml):

- a **LimitRange** sets default request and limit values for containers that omit them
- a **ResourceQuota** caps the namespace's totals (15 Pods, 1500m CPU requested, 1 GiB memory requested, and so on)

What I observed:

| Experiment | Result |
|---|---|
| [07-resource-demo.yaml](manifests/07-resource-demo.yaml): two busy-loops (about 2000m wanted) under `limits.cpu: 200m` | `kubectl top` showed **189m**, so the CPU was throttled at the limit |
| Same Pod with requests equal to limits | QoS class **Guaranteed**. Pods with requests below limits are **Burstable** |
| Pods without resources in their manifest | Received LimitRange defaults (50m/200m CPU, 32Mi/128Mi memory) |
| 32Mi memory limit with growing allocation (T3) | **OOMKilled**, exit code 137 |
| Requesting 2 CPU in the namespace (T6) | Rejected by the LimitRange, then by the ResourceQuota |
| `kubectl describe node` | "Allocated resources" showed the sums of requests and limits on the node |

Captured output: [output/06-resources.txt](output/06-resources.txt)

## 9. ConfigMaps and Secrets

Configuration is kept out of the container image, so the same image can run anywhere with different settings.

| Object | Kind | How the Pods consume it | Contents |
|---|---|---|---|
| `app-config` | ConfigMap | **Environment variables** (`envFrom`) | `APP_ENV`, `APP_GREETING`, `APP_VERSION` |
| `web-content` | ConfigMap | **Mounted file**: an nginx config template that the nginx image renders with `envsubst` at startup | the server config, with `${APP_GREETING}` and the other variables filled in |
| `web-admin` | Secret | **Mounted file**: only the `htpasswd` key, read-only, for HTTP basic auth on `/admin` | `username`, `password`, `htpasswd` |
| `web-admin` | Secret | **Environment variables** (`secretKeyRef`) in the [test client](manifests/checks/secret-env-client.yaml) | the username and password the client logs in with |

Manifests and scripts: [02-configmap.yaml](manifests/02-configmap.yaml), [scripts/create-secret.sh](scripts/create-secret.sh), and the placeholder-only [web-admin-secret.example.yaml](manifests/examples/web-admin-secret.example.yaml)

Results from [output/08-config-and-secrets.txt](output/08-config-and-secrets.txt):

```
--- no credentials:
HTTP 401
--- wrong password:
HTTP 401
--- credentials from the Secret:
Admin area: authenticated as admin on web-6dc9b4cf68-wvbr8
--- public page (values from the ConfigMap):
Hello from Kubernetes! Served by pod: web-6dc9b4cf68-wvbr8 (env=lab, version=1.1.0)
```

Notes on handling the Secret:

- **No password is stored in this repository.** [scripts/create-secret.sh](scripts/create-secret.sh) generates a random password, hashes it for nginx with `openssl passwd -apr1`, and creates the Secret directly in the cluster with `kubectl create secret generic ... --dry-run=client -o yaml | kubectl apply -f -`. The password is saved to `.local/web-admin-password`, which is git-ignored and readable only by you. Running the script again rotates the password and restarts the web Pods. In a team, a tool such as Sealed Secrets, SOPS or External Secrets would do this job.
- **Secrets are base64-encoded, not encrypted.** `kubectl get secret -o jsonpath='{.data.username}' | base64 -d` prints `admin`. Real protection comes from RBAC: neither role in section 11 can read Secrets.
- **Least exposure:** the web Pods mount only the `htpasswd` key, and it is mounted read-only. `kubectl describe secret` shows sizes, not values.
- **Changes need a restart:** environment variables and the rendered template are read only when a container starts. After editing a ConfigMap, run `kubectl rollout restart deployment/web`.

## 10. Horizontal Pod Autoscaler

[08-hpa.yaml](manifests/08-hpa.yaml) is an `autoscaling/v2` HPA for the `web` Deployment:

| Setting | Value | Why |
|---|---|---|
| Replicas | min 3, max 6 | 3 keeps high availability; 6 still fits the namespace ResourceQuota |
| CPU target | 50% of the 100m request | measured by metrics-server, which is why the Deployment must declare requests |
| Memory target | 80% of the 64Mi request | a second metric; the HPA scales on whichever metric needs more replicas |
| Scale-up policy | no stabilization window; up to +2 Pods or +100% every 15 s, whichever is larger (`selectPolicy: Max`) | react quickly to load |
| Scale-down policy | 60 s stabilization window, then at most 1 Pod every 30 s (`selectPolicy: Min`) | avoid flapping when load dips briefly |

`./scripts/hpa-demo.sh` runs a [load generator](manifests/checks/load-generator.yaml): ApacheBench with 30 keep-alive connections for 240 s. The script records the timeline below. It is trimmed from [output/09-hpa.txt](output/09-hpa.txt).

```
LOADGEN Running   19:14:42  cpu 1%/50%     replicas 3 -> desired 3
LOADGEN Running   19:14:59  cpu 125%/50%   replicas 3 -> desired 6    <- load arrives: 3 x 125/50 = 7.5, capped at max 6
LOADGEN Running   19:15:15  cpu 125%/50%   replicas 6 -> desired 6    <- doubled in one step (100% policy)
LOADGEN Running   19:16:55  cpu 216%/50%   replicas 6 -> desired 6    <- held at maxReplicas while CPU stays high
LOADGEN Succeeded 19:18:20  cpu 214%/50%   replicas 6 -> desired 6    <- 1,553,585 requests, 0 failed, ~6,470 req/s
LOADGEN deleted   19:19:59  cpu 1%/50%     replicas 6 -> desired 6    <- low, but inside the 60 s window
LOADGEN deleted   19:20:49  cpu 1%/50%     replicas 6 -> desired 5
LOADGEN deleted   19:21:21  cpu 1%/50%     replicas 5 -> desired 4    <- one Pod per 30 s
LOADGEN deleted   19:21:54  cpu 1%/50%     replicas 4 -> desired 3    <- back at minReplicas
```

Under load, `kubectl top pods` showed each of the 6 Pods at about 190–240m CPU. That is close to the 250m limit, so the Pods were being throttled. In a real system, `maxReplicas` or the per-Pod limit would be raised.

## 11. RBAC and namespace isolation

[09-rbac.yaml](manifests/09-rbac.yaml) uses only **namespaced** Roles and RoleBindings. Nothing it grants applies outside `k8s-lab`.

| ServiceAccount | Role | Can | Cannot |
|---|---|---|---|
| `web` | none | nothing; no API token is even mounted into the Pods | call the Kubernetes API at all |
| `lab-viewer` | `viewer` | get, list and watch Pods, logs, Services, ConfigMaps, events, Deployments, ReplicaSets, HPAs and EndpointSlices | read Secrets, change anything, see other namespaces or nodes |
| `lab-deployer` | `deployer` | create and update Deployments, Services, ConfigMaps and HPAs; read Pods and logs | read Secrets, delete anything, create Roles or RoleBindings (no privilege escalation), see other namespaces |

Verified in [output/10-rbac.txt](output/10-rbac.txt), with `./scripts/rbac-demo.sh`, in two ways:

1. **`kubectl auth can-i ... --as=system:serviceaccount:k8s-lab:<name>`** builds a full yes/no matrix for each identity.
2. **Real requests** authenticated only by a short-lived token from `kubectl create token lab-viewer --duration=10m`:

```
$ kubectl auth whoami                      -> system:serviceaccount:k8s-lab:lab-viewer
$ kubectl get pods -n k8s-lab              -> lists the 4 Pods
$ kubectl get secrets -n k8s-lab           -> Forbidden: cannot list resource "secrets" ... in the namespace "k8s-lab"
$ kubectl get pods -n kube-system          -> Forbidden: cannot list resource "pods" ... in the namespace "kube-system"
$ kubectl delete pod hello-pod -n k8s-lab  -> Forbidden: cannot delete resource "pods"
```

`lab-deployer` was able to run `kubectl rollout restart deployment/web`. Its attempt to create a RoleBinding, which would have granted itself more access, was refused. In the web Pods, `/var/run/secrets/kubernetes.io/serviceaccount` does not exist, because `automountServiceAccountToken: false` is set.

---

## Key concepts learned

- **Declarative over imperative:** the YAML in `manifests/` is the source of truth. `kubectl apply` makes the cluster match it, and running it again is safe. Imperative commands such as `scale`, `set image` and `rollout undo` are useful for experiments, but they drift away from the files. That is why the manifests were re-applied at the end.
- **Controllers reconcile:** Deployment → ReplicaSet → Pods. Deleting a managed Pod triggers a replacement, while deleting a bare Pod is final.
- **Labels connect everything:** Deployments select Pods by label, and so do Services. A one-letter label typo breaks traffic without any error message (T4).
- **Readiness is not the same as liveness:** readiness decides whether a Pod gets traffic, and liveness decides whether it gets restarted.
- **Admission order matters:** LimitRange defaults are applied before validation and quota checks (T6).
- **Config is not code:** ConfigMaps and Secrets let the same image run with different settings. A Secret is only as safe as the RBAC around it, because base64 is not encryption.
- **Autoscaling needs requests:** the HPA measures utilization as a percentage of each container's request. Its `behavior` policies control how fast it scales up and down.
- **Least privilege by default:** an app that never calls the API gets no token, and humans or pipelines get namespaced Roles with only the verbs they need.

## Clean up

```bash
./scripts/cleanup.sh                    # delete the k8s-lab namespace (everything in it)
minikube stop -p k8s-learning           # stop the cluster; keep it for later
./scripts/cleanup.sh --delete-cluster   # or remove the cluster entirely
```
