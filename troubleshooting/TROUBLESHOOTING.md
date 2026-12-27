# Troubleshooting log

This log has two parts:

- **Part A** covers problems I hit by accident while setting up the environment.
- **Part B** covers six failure scenarios I broke on purpose. Each one was diagnosed with `kubectl` and then fixed.

The full terminal output is in [../output/05-troubleshooting.txt](../output/05-troubleshooting.txt).

The general method was the same every time:

1. `kubectl get` showed *what* was wrong (the STATUS column).
2. `kubectl describe` and the events showed *why* the cluster refused or failed.
3. `kubectl logs` (and `--previous`) showed *why the application* failed.
4. I fixed the manifest or the live object, then confirmed the fix with `kubectl wait` or `get`.

---

## Part A: problems hit during setup

### A1. `docker` not found in WSL, and minikube status `unknown state`

**Symptom**
```
$ minikube status
status error: host: state: unknown state "minikube": docker container inspect minikube ... exit status 1
The command 'docker' could not be found in this WSL 2 distro.
We recommend to activate the WSL integration in Docker Desktop settings.
```
**Diagnosis:** `docker` resolved to the Docker Desktop shim under `/mnt/c/Program Files/Docker/...`. Running `docker.exe version` directly failed with `open //./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified`. That meant the Docker Desktop engine was simply not running. The WSL integration was not the problem, because it had worked here before.

**Fix:** I started Docker Desktop from WSL with `"/mnt/c/Program Files/Docker/Docker/Docker Desktop.exe" &` and polled `docker info` until it answered, which took about 20 s. minikube could then create the `k8s-learning` node container.

### A2. `kubectl apply --dry-run=server -f manifests/` fails with `namespaces "k8s-lab" not found`

**Symptom:** every namespaced object was rejected during a server-side dry run, even though `00-namespace.yaml` was in the same folder.

**Diagnosis:** a dry run does not persist anything. So the namespace was never actually created, and the API server rejected objects that pointed at it. A real `kubectl apply -f manifests/` would be fine, because files are applied in filename order and `00-` comes first. The dry run is the exception.

**Fix:** I applied the namespace for real first, then dry-ran the rest. [../scripts/setup.sh](../scripts/setup.sh) now applies in an explicit order: namespace, then guardrails, then workloads, then Services.

### A3. External access tests returned nothing, then a Jenkins login page

**Symptom 1:** `minikube service web-nodeport --url` printed a URL, but `curl` against it returned an empty response.

**Diagnosis 1:** with the Docker driver on WSL/Windows, the node IP (`192.168.58.2`) is not routable from the host. `minikube service` opens a tunnel to `127.0.0.1:<random>` that **only lives while the command is running**. My script piped it through `head`, which closed the command, and the tunnel with it, before `curl` ran.

**Fix 1:** I ran `minikube service ... --url` in the background, waited for the URL, ran `curl`, and only then stopped it.

**Symptom 2:** `kubectl port-forward svc/web 8080:80` plus `curl localhost:8080` returned `Authentication required ... hudson.model.Hudson.Read`, which is Jenkins HTML.

**Diagnosis 2:** `ss -ltnp | grep :8080` showed port 8080 was already taken. `ps` identified the owner as `java -jar /usr/share/java/jenkins.war --httpPort=8080`, a Jenkins systemd service in the same WSL distro. Because the port was busy, port-forward failed to bind and exited silently in the background, so `curl` reached Jenkins instead.

**Fix 2:** I forwarded to a free port instead: `kubectl port-forward -n k8s-lab svc/web 8081:80`. The response was `Hello from Kubernetes! Served by pod: web-...`.

**Lesson:** always check that the response really comes from your app. A custom response body that names the Pod made this mistake obvious.

The first-attempt output is kept as evidence in [raw-04-services-first-attempt.txt](raw-04-services-first-attempt.txt).

### A4. The Secret-protected `/admin` page let everyone in

**Symptom:** after adding HTTP basic auth to `/admin` (password file mounted from the `web-admin` Secret), the test client got `HTTP 200` with no credentials and with a wrong password. Evidence: [raw-08-admin-auth-bypass.txt](raw-08-admin-auth-bypass.txt).

**Diagnosis:** Kubernetes was fine: `kubectl exec ... ls -lL /etc/nginx/secrets/` showed the `htpasswd` file was mounted and readable. The bug was in nginx. It handles a request in phases, and `return` runs in the *rewrite* phase, which comes **before** the *access* phase where `auth_basic` checks the password. So `return 200` answered the request before auth ever ran.

**Fix:** in [02-configmap.yaml](../manifests/02-configmap.yaml), `/admin` now ends with `try_files /nonexistent @admin_ok;`. `try_files` runs after the access phase, so the request only reaches the named location that sends the response once the password is accepted. After `kubectl apply` and `kubectl rollout restart deployment/web`, the client got `401`, `401`, then `Admin area: authenticated as admin`.

**Lesson:** test the failure path, not only the happy path. "The right password works" proved nothing here; "the wrong password is refused" did.

### A5. The HPA load test's own load generator was OOMKilled

**Symptom:** during the first HPA test, the web Deployment scaled 3 → 6 as expected, but the capture script hung at `kubectl wait --for=...Succeeded pod/load-generator` and timed out. Meanwhile the HPA scaled back down to 3 without the script recording it. Evidence: [raw-09-load-generator-oomkilled.txt](raw-09-load-generator-oomkilled.txt).

**Diagnosis:** `kubectl get pod load-generator` showed `STATUS: OOMKilled`. That is the same failure as T3, but this time the problem was in my test tool, not the app. ApacheBench (`ab`) records timing data for every request in memory so it can print statistics at the end. I had passed `-n 100000000` so that `-t 240` would be the only limit, and with a 64Mi memory limit the container ran out of memory partway through. It never reached `Succeeded`, so the wait could not finish.

**Fix:** in [load-generator.yaml](../manifests/checks/load-generator.yaml), the request cap is now `-n 2000000` and the memory limit is `256Mi`, which still fits the namespace quota. The capture script also samples one continuous timeline instead of blocking on `kubectl wait`, so the scale-down is recorded even if the load generator misbehaves.

**Lesson:** load-testing tools need resource limits sized for them too, and a script should not block forever on a condition that a failure can make impossible.

### A6. A password was committed to the public repository

**Symptom:** the first version of the Secret manifest (`manifests/02-secret.yaml`) held the admin password, and its nginx hash, in plain text under `stringData`. It was pushed to the public GitHub repository. The value only worked on this local cluster, but anyone could read it.

**Diagnosis:** deleting the file in a new commit would not have been enough, because every earlier commit still contained it and `git log -p` shows it to anyone. `git log -S'<password>'` pinpointed the single commit that added it.

**Fix:**
1. **Stop storing it:** [scripts/create-secret.sh](../scripts/create-secret.sh) now generates a random password and creates the Secret directly in the cluster (`kubectl create secret generic ... --dry-run=client -o yaml | kubectl apply -f -`). The password is saved only to the git-ignored `.local/` folder. The repository keeps a placeholder-only [example](../manifests/examples/web-admin-secret.example.yaml), and `.gitignore` blocks `manifests/02-secret.yaml`, `.local/` and `*.env`.
2. **Remove it from history:** `git filter-branch --index-filter 'git rm --cached --ignore-unmatch manifests/02-secret.yaml'` rewrote every commit without the file, then I force-pushed. `git grep` across `git rev-list main` found no trace of the password or its hash afterwards.
3. **Rotate it:** a leaked password must be treated as compromised even after cleanup, because clones and caches may still hold it. Running `create-secret.sh` replaced it and restarted the Pods. A request with the old password now gets `HTTP 401`.

**Lesson:** never put real secret values in a manifest that goes into git, not even "demo" ones. If it happens: rotate the secret, remove it from history, and add a `.gitignore` rule so it can't happen again.

---

## Part B: failures injected on purpose

The broken manifests are in [broken/](broken/).

| # | Manifest | STATUS seen | Root cause | Key diagnostic | Fix |
|---|---|---|---|---|---|
| T1 | `t1-bad-image.yaml` | `ErrImagePull` then `ImagePullBackOff` | Typo in tag `nginx:1.27-alpne` | `get events`: `manifest for nginx:1.27-alpne not found` | `kubectl set image pod/t1-bad-image nginx=nginx:1.27-alpine` |
| T2 | `t2-crashloop.yaml` | `Error` / `CrashLoopBackOff`, restarts climbing | Process exits 1 because `DB_HOST` is unset | `describe`: `Exit Code: 1`; `logs`: `FATAL: required env var DB_HOST is not set` | Recreated the Pod with `env: DB_HOST=...` (a Pod's command and env can't be changed in place) |
| T3 | `t3-oomkilled.yaml` | `OOMKilled` | Memory use grows past `limits.memory: 32Mi` | `describe`: `Reason: OOMKilled`, `Exit Code: 137` (128 + SIGKILL) | Right-size the limit to the real working set. This demo grows forever, so I deleted it |
| T4 | `t4-service-selector.yaml` | Service exists, `Endpoints:` empty | Selector `app: wbe` instead of `app: web` | `describe svc` showed no endpoints; `get pods -l app=wbe` found no Pods | `kubectl patch svc ... selector app=web`; EndpointSlice then listed 3 IPs |
| T5 | `t5-unschedulable.yaml` | `Pending` | `nodeSelector: disktype=ssd`, but no node has that label | event `FailedScheduling: 0/1 nodes ... didn't match Pod's node affinity/selector` | `kubectl label node k8s-learning disktype=ssd` (afterwards I removed the label again) |
| T6 | `t6-quota-exceeded.yaml` | Rejected by `kubectl apply` (never created) | Requests 2 CPU in a namespace capped at 1500m | see the walkthrough below | Requested `cpu: 100m` instead |

### T6 walkthrough: a surprise worth writing down

I expected the ResourceQuota to reject this Pod. Something else rejected it first:

```
The Pod "t6-quota-exceeded" is invalid: spec.containers[0].resources.requests:
Invalid value: "2": must be less than or equal to cpu limit of 200m
```

The manifest set a *request* but no *limit*. The namespace's **LimitRange** then injected its default limit of `cpu: 200m`. A request can never exceed its limit, so validation failed before the quota was checked.

When I added an explicit `limits.cpu: 2`, the quota rejected the Pod as expected:

```
pods "t6-quota-exceeded" is forbidden: exceeded quota: lab-quota,
requested: limits.cpu=2,requests.cpu=2, used: limits.cpu=1450m,requests.cpu=500m,
limited: limits.cpu=3,requests.cpu=1500m
```

**Lesson:** admission controllers stack up. LimitRange defaults are applied *before* validation and quota checks, so a namespace's defaults can change what your manifest actually means.

### Other issues hit along the way

- **`kubectl logs --previous` returned "unable to retrieve container logs"** for T2. The Pod was caught mid-restart, and the previous container had already been garbage-collected. Plain `kubectl logs` still showed the crash message, because each restart prints the same error.
- **`kubectl annotate ... change-cause`** failed (`all resources must be specified before annotation changes`). The annotation value had spaces and was not quoted inside my `eval` wrapper. This was a shell quoting bug, not a Kubernetes one. As a result, `rollout history` shows `CHANGE-CAUSE <none>`.
- **`kubectl rollout undo` warned** that the live Deployment no longer matched its `last-applied-configuration`. After the rollback I ran `kubectl apply -f manifests/` again, so the files are once more the source of truth.
