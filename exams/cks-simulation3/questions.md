# Ocean

> **Total Score**: 153 points | **Passing Score**: 67% (103 points)
>
> Duration: 120 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/.

---

## Question 1 | Tenant Isolation with NetworkPolicies | 9 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 9                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `orca`                                               |
| **Resources**       | NetworkPolicy                                        |
| **File to create**  | `./exam/course/1/netpol.yaml`                        |

### Task

The namespace `orca` runs the Deployment `api` with the Service `api-svc`
(port 80). It has no NetworkPolicies, so any Pod in the cluster can reach it.
The namespaces `manta` and `beluga` run other workloads. The Pods in
`beluga` that carry the label `app=prometheus` scrape `api-svc`.

Create a NetworkPolicy `tenant-isolation` in `orca` that applies to all
Pods in `orca` and does the following:

1. Ingress is allowed only from Pods in `orca`, and from Pods with the
   label `app=prometheus` in the namespace `beluga`. Both conditions
   for the second source must hold at the same time. Allow only TCP port 80.
2. Egress is allowed only to Pods in `orca`, and to DNS (UDP and TCP port
   53) in the namespace `kube-system`.
3. Apply the NetworkPolicy and save it to `./exam/course/1/netpol.yaml`.

---

## Question 2 | CIS Benchmark for Controller Manager and Scheduler | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `kube-system`                                        |
| **Resources**       | static Pods                                          |
| **File to create**  | `./exam/course/2/kube-bench.txt`                     |

### Task

A Job template for kube-bench is in `./exams/cks-simulation3/templates/kube-bench-job.yaml`.
It runs on the control-plane node `cks-dojo`.

1. Run the Job in the `default` namespace and save the kube-bench output to
   `./exam/course/2/kube-bench.txt`.
2. The report has failed checks for the profiling endpoint of
   kube-controller-manager and kube-scheduler. Fix both on the control-plane
   node (`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`). Do not change the
   kube-apiserver.
3. Wait until both Pods are `Ready` again in `kube-system`.

---

## Question 3 | Access the API Server with curl | 7 points

|                     |                                                                                                           |
| ------------------- | --------------------------------------------------------------------------------------------------------- |
| **Points**          | 7                                                                                                         |
| **CKS Domain**      | Cluster Setup                                                                                             |
| **CKS Weight**      | 15%                                                                                                       |
| **Namespace**       | `marlin`                                                                                                  |
| **Resources**       | ServiceAccount `inventory`                                                                                |
| **Files to create** | `./exam/course/3/token`, `./exam/course/3/ca.crt`, `./exam/course/3/pods.json`, `./exam/course/3/curl.sh` |

### Task

The ServiceAccount `inventory` in `marlin` may list Pods in its namespace. You
call the API server with `curl`, not with `kubectl`.

1. Create a token for `inventory` that is valid for 1 hour. Save only the token
   to `./exam/course/3/token`.
2. Save the CA certificate of the cluster to `./exam/course/3/ca.crt`.
3. With `curl`, the token and the CA certificate, list the Pods of `marlin`
   through the API server. Take the server URL from your kubeconfig. Do not
   turn off the certificate check. Save the JSON response to
   `./exam/course/3/pods.json` and the `curl` command to
   `./exam/course/3/curl.sh`.

---

## Question 4 | Bootstrap Token for Worker Nodes | 7 points

|                     |                                                                                     |
| ------------------- | ----------------------------------------------------------------------------------- |
| **Points**          | 7                                                                                   |
| **CKS Domain**      | Cluster Hardening                                                                   |
| **CKS Weight**      | 15%                                                                                 |
| **Namespace**       | `kube-system`                                                                       |
| **Resources**       | Secret `bootstrap-token-dojo42`, ClusterRoleBinding `cks-workers-node-bootstrapper` |
| **File to create**  | -                                                                                   |

### Task

New worker nodes join the cluster with a bootstrap token. Prepare one.

1. Create the bootstrap token `dojo42.8a5f1c3e9b7d2f40`. It must only
   authenticate (no signing), belong to the extra group
   `system:bootstrappers:cks-workers`, and expire within 24 hours. The
   expiration is a UTC timestamp, for example `2026-12-08T18:00:00Z`.
2. Let the group `system:bootstrappers:cks-workers` create
   CertificateSigningRequests for node bootstrapping. Create the
   ClusterRoleBinding `cks-workers-node-bootstrapper` to the ClusterRole
   `system:node-bootstrapper`. Give the group no other rights.

You can create the token as a Secret in `kube-system`, or with `kubeadm token
create` on the control-plane node (`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`).
On this node, `kubeadm` is not in the `PATH`. It is in
`/var/lib/minikube/binaries/<version>/` and needs `--kubeconfig
/etc/kubernetes/admin.conf`.

---

## Question 5 | Scope ClusterRoles with RoleBindings | 8 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 8                                                    |
| **CKS Domain**      | Cluster Hardening                                    |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `reef-prod`, `reef-staging`                          |
| **Resources**       | ClusterRoleBinding, RoleBindings, ClusterRole        |
| **File to create**  | -                                                    |

### Task

The Group `sre` has the ClusterRoleBinding `sre-edit` to the ClusterRole `edit`.
So its members can edit objects in every namespace. Reduce this to what the
team needs:

- `view` in `reef-prod` and `reef-staging`. Use the built-in ClusterRole `view`
  and one RoleBinding `sre-view` in each namespace.
- `edit` in `reef-staging` only. Use the built-in ClusterRole `edit` and the
  RoleBinding `sre-staging-edit`.
- Read access to nodes in the whole cluster: `get`, `list` and `watch` on
  `nodes`. Create the ClusterRole `node-reader` and the ClusterRoleBinding
  `sre-node-reader`. Do not allow any other verb.
- Delete the ClusterRoleBinding `sre-edit`.

Check your work with `kubectl auth can-i ... --as=alex --as-group=sre`.

---

## Question 6 | Remove Impersonation and Wildcards | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Cluster Hardening                                    |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `walrus`                                             |
| **Resources**       | ClusterRole `platform-ops`                           |
| **File to create**  | -                                                    |

### Task

The ServiceAccount `ops-bot` in `walrus` manages workloads. It gets its
rights from the ClusterRole `platform-ops`, bound by the ClusterRoleBinding
`platform-ops`. A review found `*` rules, rights to impersonate, and rights over
RBAC objects.

Change only the ClusterRole `platform-ops` so that `ops-bot`:

- keeps `get`, `list`, `watch`, `create`, `update`, `patch` and `delete` on
  `deployments`, `statefulsets` and `daemonsets`,
- keeps `get`, `list` and `watch` on `pods` and `pods/log`,
- has no `*` in `apiGroups`, `resources` or `verbs` of any rule,
- cannot impersonate users, groups or ServiceAccounts,
- cannot change ClusterRoleBindings or Roles.

Do not change the ClusterRoleBinding, and do not create new bindings.

---

## Question 7 | SSH Hardening | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | -                                            |
| **Resources**       | sshd on `cks-dojo-m02`                       |
| **File to create**  | -                                            |

### Task

A review of the worker node `cks-dojo-m02`
(`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`) found a weak SSH setup:

- The effective sshd configuration must have `PermitRootLogin no`,
  `PasswordAuthentication no`, `PermitEmptyPasswords no` and `MaxAuthTries 3`.
- The file `/root/.ssh/authorized_keys` holds a key with the comment
  `backdoor@203.0.113.66`. Remove this key. Keep any other key.
- Apply the change to the running sshd.

Hints: `sshd -T` (capital T) prints the effective configuration. sshd uses the
first value it reads for a keyword, and `/etc/ssh/sshd_config` includes
`/etc/ssh/sshd_config.d/*.conf` near its top. `sshd -t` (lowercase t) only
checks the configuration: run it before you reload. `minikube ssh` uses SSH
too: do not lock yourself out. Keep an open session while you test.

---

## Question 8 | Write a seccomp Profile | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | `seahorse`                                   |
| **Resources**       | Deployment `sandbox-tool`                    |
| **File to create**  | `./exam/course/8/no-unshare.json`            |

### Task

The Deployment `sandbox-tool` in `seahorse` runs untrusted tools with
`seccompProfile: Unconfined`. A container could use `unshare` and `setns` to
create new namespaces. Block them:

1. Write a seccomp profile to `./exam/course/8/no-unshare.json`. The default
   action allows all syscalls. The syscalls `unshare` and `setns` return an
   error.
2. Install the profile on both nodes (`cks-dojo` and `cks-dojo-m02`) as
   `/var/lib/kubelet/seccomp/profiles/no-unshare.json`. Shell on a node:
   `minikube ssh -p cks-dojo -n <node>`, then `sudo -i`. Copy a file to a
   node: `minikube cp -p cks-dojo <file> <node>:<path>`.
3. Change `sandbox-tool` to use the profile as `Localhost` profile.

In the new Pod, `unshare -U true` must fail and normal commands such as
`touch /tmp/x` must still work.

---

## Question 9 | Limit Resources with ResourceQuota and LimitRange | 7 points

|                     |                                                |
| ------------------- | ---------------------------------------------- |
| **Points**          | 7                                              |
| **CKS Domain**      | Minimize Microservice Vulnerabilities          |
| **CKS Weight**      | 20%                                            |
| **Namespace**       | `turtle`                                       |
| **Resources**       | ResourceQuota, LimitRange, Deployment `worker` |
| **File to create**  | -                                              |

### Task

The namespace `turtle` has no limits. The Deployment `worker` runs 3
replicas without resource requests or limits. Add these objects:

1. ResourceQuota `tenant-quota` with these hard limits: `pods` 10,
   `requests.cpu` 2, `requests.memory` 2Gi, `limits.cpu` 4, `limits.memory`
   4Gi, `services.nodeports` 0.
2. LimitRange `tenant-defaults` for containers: default limit `cpu` 500m and
   `memory` 256Mi, default request `cpu` 100m and `memory` 128Mi, maximum
   `cpu` 1 and `memory` 1Gi.

A Pod without resources must get the defaults. A Pod that asks for 2 CPU and
a Service of type `NodePort` must be rejected. `worker` must have 3 available
replicas at the end.

---

## Question 10 | Move Credentials out of a ConfigMap | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `octopus`                                    |
| **Resources**       | ConfigMap `app-config`, Deployment `billing` |
| **File to create**  | -                                            |

### Task

The ConfigMap `app-config` in `octopus` holds `LOG_LEVEL`, `DB_HOST` and
`DB_PASSWORD`. The Deployment `billing` loads all keys as environment
variables with `envFrom`. A password in a ConfigMap is not acceptable.

1. Create the Secret `billing-db` with the key `password`. Use the value of
   `DB_PASSWORD` from the ConfigMap.
2. Remove `DB_PASSWORD` from the ConfigMap. Keep the other keys.
3. Mount the Secret into `billing` read-only at `/etc/billing/db`. The file
   mode must be `0400`.
4. `LOG_LEVEL` and `DB_HOST` stay environment variables. `DB_PASSWORD` must no
   longer be an environment variable.

The new Pod must run, and the password must not show in its environment.

---

## Question 11 | Pod-to-Pod Encryption with WireGuard | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `squid`                                      |
| **Resources**       | FelixConfiguration `default`                 |
| **File to create**  | `./exam/course/11/m02-pubkey.txt`            |

### Task

The cluster uses Calico. Traffic between Pods on different nodes is not
encrypted. In `squid`, the Deployment `server` (Service `server-svc`)
runs on `cks-dojo-m02` and the Deployment `client` runs on `cks-dojo`.

1. Turn on WireGuard encryption in Calico. Set the field `wireguardEnabled` to
   `true` in the FelixConfiguration `default` (`felixconfiguration.crd.projectcalico.org`).
2. Check that both nodes got a WireGuard public key. Calico stores it in the
   node annotation `projectcalico.org/WireguardPublicKey`.
3. Write the public key of `cks-dojo-m02` to `./exam/course/11/m02-pubkey.txt`.

`client` must still reach `server-svc`. The traffic must go through the
interface `wireguard.cali` of the node. It can take up to a minute until
WireGuard is up.

---

## Question 12 | Shared Volume with fsGroup | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `coral`                                      |
| **Resources**       | Deployment `report-gen`                      |
| **File to create**  | `./exam/course/12/id.txt`                    |

### Task

The Deployment `report-gen` in `coral` has two containers. `writer`
writes `/data/report.txt` every 10 seconds. `reader` prints it. Both share an
`emptyDir` volume and run as root. Harden the Pod template:

- Pod level: `runAsUser: 2000`, `runAsGroup: 3000`, `fsGroup: 4000`,
  `runAsNonRoot: true`.
- Both containers: `allowPrivilegeEscalation: false`, drop all capabilities,
  `readOnlyRootFilesystem: true`.

`writer` must still write `/data/report.txt`, and the file must belong to
group 4000. Save the output of `id` from inside the `writer` container to
`./exam/course/12/id.txt`.

---

## Question 13 | Scan a Pod Manifest with kubesec | 8 points

|                     |                                                                       |
| ------------------- | --------------------------------------------------------------------- |
| **Points**          | 8                                                                     |
| **CKS Domain**      | Supply Chain Security                                                 |
| **CKS Weight**      | 20%                                                                   |
| **Namespace**       | `dolphin`                                                             |
| **Resources**       | Pod `kubesec-demo`                                                    |
| **Files to create** | `./exam/course/13/pod.yaml` (change), `./exam/course/13/kubesec.json` |

### Task

`./exam/course/13/pod.yaml` is the manifest of the Pod `kubesec-demo`. Scan it
with `kubesec` and make it safe.

1. Change `pod.yaml` until `kubesec` reports no critical finding and a score
   of at least 8.
2. Save the JSON report of the final scan to `./exam/course/13/kubesec.json`.
3. Create the Pod in the namespace `dolphin`.

The container in the live Pod must meet all of these:

- Not privileged, and the Pod does not use the host PID namespace.
- Runs as non-root (`runAsNonRoot: true`) with a UID above 10000.
- Read-only root filesystem.
- Drops all capabilities (`ALL`).
- CPU and memory requests and limits.
- A seccomp profile (`RuntimeDefault` or `Localhost`).

Keep the image and the command of the container. The Pod must be Running.

---

## Question 14 | Lint a Deployment with KubeLinter | 7 points

|                     |                                                                          |
| ------------------- | ------------------------------------------------------------------------ |
| **Points**          | 7                                                                        |
| **CKS Domain**      | Supply Chain Security                                                    |
| **CKS Weight**      | 20%                                                                      |
| **Namespace**       | `starfish`                                                               |
| **Resources**       | Deployment `lint-demo`                                                   |
| **Files to create** | `./exam/course/14/deployment.yaml` (change), `./exam/course/14/lint.txt` |

### Task

`./exam/course/14/deployment.yaml` is the manifest of the Deployment
`lint-demo`. Check it with `kube-linter` (version 0.8.3) and the default
checks.

1. Change `deployment.yaml` until `kube-linter lint ./exam/course/14/deployment.yaml`
   reports no lint errors and exits with 0.
2. Save the output of the final run to `./exam/course/14/lint.txt`.
3. Apply the manifest in the namespace `starfish`. The Deployment must become
   available.

Do not add a KubeLinter config file. Do not use `ignore-check.kube-linter.io`
annotations. The image is `nginx`: pin a tag that works for a non-root user,
for example `nginx:1.25-alpine`. nginx needs writable directories for its
cache and PID file.

---

## Question 15 | Minimize the Base Image | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `urchin`                                     |
| **Resources**       | Deployment `report`                          |
| **Files to change** | `./exam/course/15/Dockerfile`                |

### Task

`./exam/course/15/` has a `Dockerfile` and the script `app.sh`. The image is
large and runs as root.

1. Rewrite the `Dockerfile`: base image `alpine:3.20`, no package
   installation, copy `app.sh`, run as the user with UID `10001`.
2. Build the image `cks/report:1.0` into the cluster. Run this from the repo
   root: `minikube -p cks-dojo image build --all -t cks/report:1.0 ./exam/course/15`.
   The flag `--all` builds on both nodes. If the path does not exist,
   minikube prints nothing and exits with 0. Check the image:
   `minikube ssh -p cks-dojo -n <node> -- sudo crictl images | grep report`.
3. Create the Deployment `report` in `urchin` with this image and
   `imagePullPolicy: Never`. The Pod must run as UID `10001` and be Running.

The final image must be smaller than 10 MB.

---

## Question 16 | Find Leaked Secrets with Trivy | 8 points

|                     |                                                               |
| ------------------- | ------------------------------------------------------------- |
| **Points**          | 8                                                             |
| **CKS Domain**      | Supply Chain Security                                         |
| **CKS Weight**      | 20%                                                           |
| **Namespace**       | -                                                             |
| **Files to create** | `./exam/course/16/secrets.json`, `./exam/course/16/files.txt` |

### Task

`./exam/course/16/app/` is a source tree. Some files hold leaked secrets.

1. Scan the tree with `trivy fs --scanners secret` and save the JSON report to
   `./exam/course/16/secrets.json`.
2. Write the paths of the files with findings to `./exam/course/16/files.txt`,
   one path per line, sorted. Use paths relative to `./exam/course/16/`, for
   example `app/src/main.py`.
3. Remove the secrets: delete a file that is only a secret, and delete the
   secret lines from the other files. A new scan of `app/` must find nothing.

Keep `config/settings.py` and the other files in the tree. Do not change the
files without secrets.

---

## Question 17 | Override a Falco Default Rule | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `falco`, `moray`                             |
| **Resources**       | Helm release `falco`, Deployment `toolbox`   |
| **File to create**  | `./exam/course/17/alert.json`                |

### Task

Falco runs in the namespace `falco`. It was installed with Helm as the release
`falco` (chart `falcosecurity/falco`, version `9.2.2`). It loads its default
rules from `/etc/falco/falco_rules.yaml`. Run `helm` in the exam shell, not on
a node: `helm -n falco list` shows the release.

1. Override the default rule `Terminal shell in container` in a custom rules
   file that you add through the Helm values (`customRules`). Use the Falco
   `override` syntax. New priority: `ERROR`. New output:

   ```text
   Shell in container: user=%user.name pod=%k8s.pod.name ns=%k8s.ns.name cmd=%proc.cmdline
   ```

2. Turn on JSON output through the Helm values. Keep the existing Helm values
   (`helm get values falco -n falco`): use `--reuse-values` or include them.
3. Open a shell with a terminal in the Pod of the Deployment `toolbox` in
   `moray`: `kubectl exec -it ... -- sh`.
4. Save one JSON alert line of this shell from the Falco logs to
   `./exam/course/17/alert.json`. The file holds only this line.

Do not edit or copy the default rules file.

---

## Question 18 | Find Mutable Pods | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `nautilus`                                   |
| **Resources**       | Pods                                         |
| **File to create**  | `./exam/course/18/mutable.txt`               |

### Task

The namespace `nautilus` has six Pods. A Pod is immutable when every
container has `readOnlyRootFilesystem: true` and is not privileged.

1. Write the names of the Pods that are not immutable to
   `./exam/course/18/mutable.txt`, one name per line, sorted.
2. Delete these Pods. The immutable Pods must keep running.

---

## Question 19 | Audit Log Forensics | 8 points

|                     |                                                                                             |
| ------------------- | ------------------------------------------------------------------------------------------- |
| **Points**          | 8                                                                                           |
| **CKS Domain**      | Monitoring, Logging and Runtime Security                                                    |
| **CKS Weight**      | 20%                                                                                         |
| **Namespace**       | `lobster`                                                                                   |
| **Resources**       | ServiceAccount `reporter`, RoleBindings                                                     |
| **Files to create** | `./exam/course/19/ip.txt`, `./exam/course/19/secrets.txt`, `./exam/course/19/forbidden.txt` |

### Task

A token of the ServiceAccount `reporter` in `lobster` leaked, and someone
used it from outside the cluster. The audit log of that time is in
`./exam/course/19/audit.log`: one event per line, only the stage
`ResponseComplete`. The nodes use `192.168.49.0/24`, the Pods
`10.244.0.0/16`.

1. Write the outside IP that used the token of `reporter` to
   `./exam/course/19/ip.txt`.
2. Write the names of the Secrets that were read successfully from this IP to
   `./exam/course/19/secrets.txt`, one name per line, sorted.
3. Write the number of requests from this IP that were forbidden to
   `./exam/course/19/forbidden.txt`.
4. Delete the RoleBinding `reporter-secrets`. Keep the other RoleBindings in
   `lobster`.
5. Make all existing tokens of `reporter` invalid: delete the ServiceAccount
   and create it again with the same name.

---

## Question 20 | Container Forensics with crictl | 8 points

|                     |                                                                                               |
| ------------------- | --------------------------------------------------------------------------------------------- |
| **Points**          | 8                                                                                             |
| **CKS Domain**      | Monitoring, Logging and Runtime Security                                                      |
| **CKS Weight**      | 20%                                                                                           |
| **Namespace**       | `stingray`                                                                                    |
| **Resources**       | Deployments `api`, `cache`, `worker`                                                          |
| **Files to create** | `./exam/course/20/deployment.txt`, `./exam/course/20/path.txt`, `./exam/course/20/sha256.txt` |

### Task

The namespace `stingray` has the Deployments `api`, `cache` and `worker`.
In one container, a process keeps trying to connect to `10.66.6.6:6667`. Its
process name looks like a kernel thread.

Find the process and its container on the nodes
(`minikube -p cks-dojo ssh -n <node>`, then `sudo -i`) with `/proc` and `crictl`.

1. Write the name of the Deployment to `./exam/course/20/deployment.txt`.
2. Write the full path of the executable of the process, as the container sees
   it, to `./exam/course/20/path.txt`.
3. Write the SHA256 of the executable to `./exam/course/20/sha256.txt`.
4. Delete the Deployment. Keep `api` and `worker` running.

---
