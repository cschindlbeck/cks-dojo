# CKS Simulation 1

> **Total Score**: 153 points | **Passing Score**: 67% (103 points)
>
> Duration: 120 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/ (mirrors the real exam's /opt/course/N/ convention).

---

## Question 1 | Audit Logging | 8 points

|                     |                                            |
| ------------------- | ------------------------------------------ |
| **Points**          | 8                                          |
| **CKS Domain**      | Cluster Setup                              |
| **CKS Weight**      | 15%                                        |
| **Namespace**       | -                                           |
| **File to create**  | `./exam/course/1/audit-policy.yaml`        |

### Task

The security team wants an audit policy that logs all requests to `secrets` and
`configmaps` at the `RequestResponse` level, and all other requests at the
`Metadata` level.

1. Write the policy to `./exam/course/1/audit-policy.yaml`.
2. Copy it onto the control-plane node at `/etc/kubernetes/audit-policy.yaml`
   (`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`).
3. Edit the kube-apiserver static pod manifest on the control-plane node
   (`/etc/kubernetes/manifests/kube-apiserver.yaml`) to mount that file and a
   `/var/log/kubernetes/audit/` log directory, and add:
   - `--audit-policy-file=/etc/kubernetes/audit-policy.yaml`
   - `--audit-log-path=/var/log/kubernetes/audit/audit.log`
4. Confirm kube-apiserver restarts and the audit log file is being written to.

---

## Question 2 | NetworkPolicy Default Deny | 10 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 10                                           |
| **CKS Domain**      | Cluster Setup                                |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `net-hardening`                              |
| **Resources**       | NetworkPolicies                              |
| **File to create**  | `./exam/course/2/netpol.yaml`                |

### Task

The `net-hardening` namespace has two Deployments: `frontend` (label
`app=frontend`) and `backend` (label `app=backend`, exposed via Service
`backend-svc` on port 80).

Write NetworkPolicies to `./exam/course/2/netpol.yaml` and apply them. You can
use as many NetworkPolicies as you need, with any names. The result must be:
- By default, no ingress traffic is allowed to any pod in `net-hardening`.
- Pods labeled `app=frontend` are allowed to reach pods labeled `app=backend`
  on TCP port 80.
- No other traffic is allowed to `backend`.

---

## Question 3 | RBAC Least Privilege | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Cluster Hardening                            |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `rbac-lab`                                   |
| **Resources**       | Role, RoleBinding                            |
| **File to create**  | `./exam/course/3/rbac.yaml`                  |

### Task

ServiceAccount `viewer-bot` exists in namespace `rbac-lab`. Create a Role and
RoleBinding, saved to `./exam/course/3/rbac.yaml`, so that `viewer-bot` can
`get`, `list`, and `watch` **pods** and **configmaps** in `rbac-lab`, and
nothing else - it must not be able to create pods, or read secrets.

---

## Question 4 | Kubelet Hardening | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | -                                             |
| **File to create**  | `./exam/course/4/kubelet-config.yaml`        |

### Task

On the worker node `cks-dojo-m02` (`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`),
edit `/var/lib/kubelet/config.yaml` so that:
- `authentication.anonymous.enabled` is `false`.
- `readOnlyPort` is `0`.

Restart kubelet for the change to take effect, then save a copy of the edited
config to `./exam/course/4/kubelet-config.yaml`.

---

## Question 5 | seccomp Enforcement | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `workload-security`                          |
| **Resources**       | Pod `seccomp-demo`                           |
| **File to create**  | `./exam/course/5/seccomp-test.txt`           |

### Task

A custom seccomp profile that denies `chmod` is already installed on every
node at `/var/lib/kubelet/seccomp/profiles/deny-chmod.json`.

Create a Pod named `seccomp-demo` in `workload-security` (image `busybox:1.36`,
command `sleep 3600`) that uses this profile via
`securityContext.seccompProfile` (`type: Localhost`,
`localhostProfile: profiles/deny-chmod.json`).

Confirm the profile is enforced by running `chmod 777 /tmp` inside the
container and observing it fail, then save that command's output to
`./exam/course/5/seccomp-test.txt`.

---
## Question 6 | kube-bench Remediation | 6 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 6                                            |
| **CKS Domain**      | Cluster Setup                                |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | -                                            |
| **File to create**  | `./exam/course/6/kube-bench-report.txt`      |

### Task

Run kube-bench against the control-plane node using the provided
`./exams/cks-simulation1/templates/kube-bench-job.yaml`, and save its output to
`./exam/course/6/kube-bench-report.txt`.

Then remediate the finding about kube-apiserver profiling by adding
`--profiling=false` to the kube-apiserver static pod manifest on the
control-plane node (`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`),
alongside the audit flags already added in Question 1 - do not remove them.

---

## Question 7 | Pod SecurityContext Hardening | 10 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 10                                           |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `workload-security`                          |
| **Resources**       | Deployment `hardened-app`                    |
| **File to create**  | `./exam/course/7/hardened-app.yaml`          |

### Task

Create a Deployment named `hardened-app` in `workload-security`
(image `busybox:1.36`, command `sleep 3600`) with:
- `runAsNonRoot: true` and `runAsUser` set to a non-zero UID.
- `readOnlyRootFilesystem: true`.
- `allowPrivilegeEscalation: false`.
- `capabilities.drop: ["ALL"]`.

Save the manifest to `./exam/course/7/hardened-app.yaml`.

---

## Question 8 | Pod Security Admission | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `psa-lab`                                    |
| **Resources**       | Namespace label                              |
| **File to create**  | -                                            |

### Task

Label the `psa-lab` namespace to enforce the `restricted` Pod Security
Standard. Confirm `./exams/cks-simulation1/templates/bad-pod.yaml` (a privileged Pod) is rejected
once the label is applied.

---

## Question 9 | Image Vulnerability Scanning | 10 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 10                                           |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `supply-chain`                               |
| **Resources**       | Deployment `web-supply-chain`                |
| **Files to create** | `./exam/course/9/trivy-report.json`, `./exam/course/9/deployment.yaml` |

### Task

1. Scan the image `node:14` with trivy for CRITICAL vulnerabilities. Save the
   report in JSON format to `./exam/course/9/trivy-report.json`. The report
   shows CRITICAL vulnerabilities, so `node:14` must never run in the cluster.
2. Deploy the patched image `node:20-alpine` instead: create the Deployment
   `web-supply-chain` in `supply-chain` with this image and the command
   `sleep 3600`. The Pod must be Running.
3. Save the manifest to `./exam/course/9/deployment.yaml`.

---

## Question 10 | etcd Encryption at Rest | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | -                                            |
| **File to create**  | `./exam/course/10/encryption-config.yaml`    |

### Task

Configure encryption at rest for Secrets:

1. Write an `EncryptionConfiguration` (aescbc provider) to
   `./exam/course/10/encryption-config.yaml`.
2. Copy it onto the control-plane node at
   `/etc/kubernetes/enc/encryption-config.yaml`
   (`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`).
3. Add `--encryption-provider-config=/etc/kubernetes/enc/encryption-config.yaml`
   to the kube-apiserver static pod manifest (alongside the flags from
   Questions 1 and 6 - do not remove them), with a matching volume mount.
4. Create a Secret named `cks-secret` in the `default` namespace and confirm,
   by reading it directly out of etcd, that its value is stored encrypted
   (prefixed `k8s:enc:`).

---

## Question 11 | Falco Runtime Security | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `monitoring`                                 |
| **File to create**  | `./exam/course/11/falco-alert.txt`           |

### Task

Deploy Falco via Helm into the `monitoring` namespace. Once it's running,
trigger a runtime security event (e.g. get an interactive shell in any running
container with `kubectl exec -it ... -- sh`, which trips Falco's built-in
"Terminal shell in container" rule), then save the matching alert line from
the Falco pod's logs to `./exam/course/11/falco-alert.txt`.

---


## Question 12 | ServiceAccount Token Hardening | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Hardening                            |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `sa-lab`                                     |
| **Resources**       | ServiceAccounts, Deployment `token-app`      |
| **File to create**  | -                                            |

### Task

The Deployment `token-app` in `sa-lab` runs with the `default` ServiceAccount
and gets an API token mounted, but it never talks to the Kubernetes API.

1. Make sure Pods that use the `default` ServiceAccount in `sa-lab` do not get
   a token mounted automatically.
2. Create a ServiceAccount `token-app-sa` in `sa-lab` and make `token-app` use
   it.
3. The `token-app` Pods must not have a ServiceAccount token mounted, and must
   be Running.

---

## Question 13 | Restrict API Access | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Hardening                            |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `ci`                                         |
| **Resources**       | ClusterRoleBindings, Role, RoleBinding       |
| **File to create**  | -                                            |

### Task

A security review found two problems with access to the Kubernetes API:

- Anonymous requests can read resources in the cluster.
- The ServiceAccount `ci-bot` in namespace `ci` has `cluster-admin` rights.

Fix both:

1. Remove the access of anonymous users. Do not change any `system:` binding.
2. Remove the `cluster-admin` access of `ci-bot`. Then give it only the verbs
   `get`, `list`, `watch`, `create`, `update`, `patch` and `delete` on
   `deployments` in namespace `ci`, with a Role and a RoleBinding named
   `ci-deployer`.

---

## Question 14 | Minimize Host OS Footprint | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | -                                            |
| **File to create**  | `./exam/course/14/service.txt`               |

### Task

A process on the worker node `cks-dojo-m02`
(`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`) listens on TCP port `9999`. The
node does not need it.

1. Find the systemd service that starts this process.
2. Stop the service and make sure it does not start again after a reboot.
3. Delete the binary that the service runs.
4. Write the name of the service unit (for example `foo.service`) to
   `./exam/course/14/service.txt`.

---

## Question 15 | Secrets as Volumes | 5 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 5                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `secret-lab`                                 |
| **Resources**       | Secret `db-credentials`, Deployment `db-client` |
| **File to create**  | `./exam/course/15/password.txt`              |

### Task

The Deployment `db-client` in `secret-lab` reads the Secret `db-credentials`
into environment variables. Environment variables can leak into logs and crash
dumps.

1. Write the decoded value of the key `password` of the Secret
   `db-credentials` to `./exam/course/15/password.txt`.
2. Change `db-client` so that no container gets a value of the Secret through
   an environment variable.
3. Mount the Secret `db-credentials` read-only at `/etc/db-credentials` in the
   container instead. The Pod must be Running.

---

## Question 16 | Static Analysis of Dockerfile and Manifest | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | -                                            |
| **Files to change** | `./exam/course/16/Dockerfile`, `./exam/course/16/deployment.yaml` |

### Task

Do a manual static analysis of the two files in `./exam/course/16/`.

1. `Dockerfile` has two security issues. Fix them. If you need a user, use
   `nobody` (UID 65534).
2. `deployment.yaml` has two security issues. Fix them.

Only change or delete lines. Do not add lines, and do not change the base
image, the container image or the command. You do not need to build the image
or apply the manifest.

---

## Question 17 | Permitted Image Registries | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `registry-lab`                               |
| **Resources**       | ValidatingAdmissionPolicy, ValidatingAdmissionPolicyBinding |
| **File to create**  | `./exam/course/17/policy.yaml`               |

### Task

In namespace `registry-lab`, Pods may only use images from the registry
`registry.k8s.io`.

1. Create a ValidatingAdmissionPolicy named `allowed-registries` that rejects
   a Pod if one of its containers uses an image that does not start with
   `registry.k8s.io/`.
2. Create a ValidatingAdmissionPolicyBinding named
   `allowed-registries-binding` that enforces (denies) the policy only in
   namespace `registry-lab`.
3. Save both objects to `./exam/course/17/policy.yaml`.

Other namespaces must not be affected.

---

## Question 18 | SBOM | 6 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 6                                            |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | -                                            |
| **Files to create** | `./exam/course/18/sbom.spdx.json`, `./exam/course/18/busybox-version.txt` |

### Task

1. Create a Software Bill of Materials (SBOM) in SPDX JSON format for the
   image `alpine:3.20.3`. Save it to `./exam/course/18/sbom.spdx.json`. Use
   `trivy` or `bom`.
2. Find the version of the package `busybox` in this SBOM. Write only the
   version string (for example `1.2.3-r4`) to
   `./exam/course/18/busybox-version.txt`.

---

## Question 19 | Investigate a Suspicious Process | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `runtime-lab`                                |
| **Resources**       | Deployments `api-gateway`, `report-worker`, `cache-sync` |
| **File to create**  | `./exam/course/19/deployment.txt`            |

### Task

One of the three Deployments in `runtime-lab` is compromised: its container
reads the file `/etc/shadow` again and again.

1. Find the Deployment. You can use Falco (Question 11), `crictl` or `ps` on
   the nodes, or any other method.
2. Scale that Deployment to 0 replicas. Do not delete it, and do not change
   the other two Deployments.
3. Write the name of the Deployment to `./exam/course/19/deployment.txt`.

---

## Question 20 | Container Immutability | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `immutable-lab`                              |
| **Resources**       | Deployment `nginx-immutable`                 |
| **File to create**  | -                                            |

### Task

Make the container of the Deployment `nginx-immutable` in `immutable-lab`
immutable at runtime:

1. Set `readOnlyRootFilesystem: true` on the container.
2. nginx must still run and serve its start page on port 80. Give it writable
   `emptyDir` volumes only for the paths it must write to.

---
