# Local Kubernetes and kubectl setup: learning program

This project runs a local, single-node Kubernetes cluster with **minikube** on **WSL 2 + Docker Desktop**, managed entirely with `kubectl` and declarative YAML.

It covers:

- Pods, Deployments, Services, ConfigMaps, LimitRanges and ResourceQuotas
- self-healing, scaling and rolling updates
- internal and external networking
- resource limits
- six deliberately broken scenarios, each diagnosed and fixed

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
├── troubleshooting/    # TROUBLESHOOTING.md + broken/ manifests used for failure drills
├── output/             # captured terminal output for each task
└── scripts/            # setup.sh, verify.sh, cleanup.sh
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
- an nginx config mounted from a ConfigMap ([02-configmap.yaml](manifests/02-configmap.yaml)), so every response names the Pod that served it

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
Hello from Kubernetes! Served by pod: web-867fb96c69-spfcg
Hello from Kubernetes! Served by pod: web-867fb96c69-bzhlz
Hello from Kubernetes! Served by pod: web-867fb96c69-vgg9n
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

Final state, from [output/07-final-state-kubectl-get-all.txt](output/07-final-state-kubectl-get-all.txt):

```
NAME                       READY   STATUS    RESTARTS   AGE     IP            NODE
pod/hello-pod              1/1     Running   0          7m52s   10.244.0.5    k8s-learning
pod/web-867fb96c69-bzhlz   1/1     Running   0          6m34s   10.244.0.16   k8s-learning
pod/web-867fb96c69-spfcg   1/1     Running   0          6m31s   10.244.0.17   k8s-learning
pod/web-867fb96c69-vgg9n   1/1     Running   0          6m37s   10.244.0.15   k8s-learning

NAME                   TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
service/web            ClusterIP   10.107.36.115   <none>        80/TCP         6m13s
service/web-nodeport   NodePort    10.108.74.222   <none>        80:30080/TCP   6m13s

NAME                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/web   3/3     3            3           7m43s

NAME                             DESIRED   CURRENT   READY   AGE
replicaset.apps/web-79d477fddd   0         0         0       7m27s   (old 1.28 revision, kept for rollback)
replicaset.apps/web-867fb96c69   3         3         3       7m43s
```

## 7. Resource troubleshooting (Task 7)

I caused six common failures on purpose: `ImagePullBackOff`, `CrashLoopBackOff`, `OOMKilled`, a Service with no endpoints, a `Pending` Pod that can't be scheduled, and a Pod rejected by quota. I diagnosed each with `get`, `describe`, `events` and `logs`, then fixed it. I also logged three real problems from setup: Docker Desktop not running, a dry-run ordering error, and a port clash with Jenkins.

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

---

## Key concepts learned

- **Declarative over imperative:** the YAML in `manifests/` is the source of truth. `kubectl apply` makes the cluster match it, and running it again is safe. Imperative commands such as `scale`, `set image` and `rollout undo` are useful for experiments, but they drift away from the files. That is why the manifests were re-applied at the end.
- **Controllers reconcile:** Deployment → ReplicaSet → Pods. Deleting a managed Pod triggers a replacement, while deleting a bare Pod is final.
- **Labels connect everything:** Deployments select Pods by label, and so do Services. A one-letter label typo breaks traffic without any error message (T4).
- **Readiness is not the same as liveness:** readiness decides whether a Pod gets traffic, and liveness decides whether it gets restarted.
- **Admission order matters:** LimitRange defaults are applied before validation and quota checks (T6).

## Clean up

```bash
./scripts/cleanup.sh                    # delete the k8s-lab namespace (everything in it)
minikube stop -p k8s-learning           # stop the cluster; keep it for later
./scripts/cleanup.sh --delete-cluster   # or remove the cluster entirely
```
