# CKS Simulation 4

> **Total Score**: 73 points | **Passing Score**: 67% (49 points)
>
> Duration: 75 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/ (mirrors the real exam's /opt/course/N/ convention).
>
> This exam trains weak spots: node work with `sudo -i`, kube-bench, Docker, Secret encoding, CiliumNetworkPolicy, Falco rule syntax and audit policies. 10 questions in 75 minutes is the pace of the real exam.

---

## Question 1 | kubeconfig Contexts and Client Certificates | 5 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 5                                                    |
| **CKS Domain**      | Cluster Hardening                                    |
| **CKS Weight**      | 15%                                                  |
| **File to use**     | `./exam/course/1/kubeconfig`                         |
| **Files to create** | `./exam/course/1/contexts`, `./exam/course/1/auditor.crt`, `./exam/course/1/auditor-org` |

### Task

The file `./exam/course/1/kubeconfig` holds the access data of three users. Do
not merge it into your own kubeconfig.

1. Write the names of all contexts in this file to `./exam/course/1/contexts`,
   one name per line.
2. Write the client certificate of the user `auditor` to
   `./exam/course/1/auditor.crt`. The file must hold the decoded certificate,
   a PEM block that starts with `-----BEGIN CERTIFICATE-----`.
3. Write the organization (`O`) in the subject of this certificate to
   `./exam/course/1/auditor-org`. Write only the value, for example
   `developers`.

---

## Question 2 | kube-bench on Both Nodes | 8 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 8                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Nodes**           | `cks-dojo`, `cks-dojo-m02`                           |
| **Files to create** | `./exam/course/2/master.txt`, `./exam/course/2/node.txt` |

### Task

There are two Job templates for kube-bench in
`./exams/cks-simulation4/templates/`. `kube-bench-master.yaml` runs on the
control-plane node `cks-dojo`, and `kube-bench-node.yaml` runs on the worker
node `cks-dojo-m02`. Run them in the namespace `default`.

These kube-bench checks fail:

- `1.1.12` on `cks-dojo`
- `1.1.13` on `cks-dojo`
- `4.1.9` on `cks-dojo-m02`

1. Fix the three checks on the node where they fail. Follow the remediation
   text of kube-bench. To open a root shell on a node, run
   `minikube ssh -p cks-dojo -n <node>`, then `sudo -i`. The control-plane node
   has no user `etcd`. Create it as a system user, with a group of the same
   name.
2. Run kube-bench again, only for these three checks. Save the output of the
   control-plane run to `./exam/course/2/master.txt` and the output of the
   worker run to `./exam/course/2/node.txt`. The files must show the checks as
   `PASS`, and no other checks.

Do not change other files. All Pods in `kube-system` must keep running.

---

## Question 3 | Harden the Docker Daemon | 9 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 9                                                    |
| **CKS Domain**      | System Hardening                                     |
| **CKS Weight**      | 10%                                                  |
| **Node**            | `cks-dojo-m02`                                       |
| **File to create**  | `/etc/docker/daemon.json` on `cks-dojo-m02`          |

### Task

The worker node `cks-dojo-m02` runs a Docker daemon. Kubernetes uses
containerd directly, so Docker changes do not affect the Pods. Open a root
shell on the node: `minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`.

1. Create the file `/etc/docker/daemon.json` to configure the Docker daemon:
   - Containers on the default bridge network cannot talk to each other.
   - Processes in containers cannot gain new privileges. This is the default
     for all containers.

   Restart Docker. Docker must run.
2. Start the container `web` from the image `busybox:1.36` with the command
   `httpd -f -p 8080 -h /etc`. The container:
   - has a read-only root filesystem
   - drops all Linux capabilities
   - runs as user ID `1000`
   - has a memory limit of 64 MiB
   - has the restart policy `unless-stopped`
3. Start the container `client` from the image `busybox:1.36` with the
   command `sleep 86400`, on the default bridge network. It has a read-only
   root filesystem and runs as user ID `1000`.

The image `busybox:1.36` is already on the node.

---

## Question 4 | Secret Values without Surprises | 6 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 6                                                    |
| **CKS Domain**      | Minimize Microservice Vulnerabilities                |
| **CKS Weight**      | 20%                                                  |
| **Namespace**       | `mail-relay`                                         |
| **Resources**       | Secrets `smtp-auth`, `partner-api`, `relay-ca`       |
| **Files**           | `./exam/course/4/relay-ca.crt` (given), `./exam/course/4/api-key` (to create) |

### Task

1. The Secret `smtp-auth` has the keys `user` and `password`. Someone encoded
   `password` with `echo` and without `-n`, so the value ends with a newline.
   Remove the newline. The rest of the value and the key `user` stay the
   same.
2. Save the plain value of the key `api-key` of the Secret `partner-api` to
   `./exam/course/4/api-key`. The file holds only the value, with no newline
   at the end.
3. Create the Secret `relay-ca` with the key `ca.crt`. Its value is the
   content of `./exam/course/4/relay-ca.crt`, byte for byte.

---

## Question 5 | Rotate an Immutable Secret | 6 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 6                                                    |
| **CKS Domain**      | Minimize Microservice Vulnerabilities                |
| **CKS Weight**      | 20%                                                  |
| **Namespace**       | `orders`                                             |
| **Resources**       | Secret `db-con`, Pod `order-sync`, Deployment `order-api` |

### Task

The immutable Secret `db-con` holds the key `DB_PASSWORD`. The Pod
`order-sync` and the Deployment `order-api` read it as an environment
variable.

1. Change `DB_PASSWORD` to `0rders-R0tated-2026`, with no newline. The Secret
   must stay immutable.
2. Both workloads must use the new value. Keep their names. The Pod
   `order-sync` and the Pod of `order-api` must run.

---

## Question 6 | ConfigMap to Secret | 5 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 5                                                    |
| **CKS Domain**      | Minimize Microservice Vulnerabilities                |
| **CKS Weight**      | 20%                                                  |
| **Namespace**       | `reporting`                                          |
| **Resources**       | ConfigMap `app-data`, Deployment `report-ui`         |

### Task

The Deployment `report-ui` mounts the ConfigMap `app-data` at `/app/config`.
The ConfigMap holds credentials.

1. Create the Secret `app-data` in `reporting` with the same keys and values.
2. Change `report-ui` so that it mounts the Secret at `/app/config` instead of
   the ConfigMap. The mount must be read-only.
3. Delete the ConfigMap `app-data`.

The Pod must run and show the same files as before.

---

## Question 7 | CiliumNetworkPolicy with a Deny Rule | 8 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 8                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `edge`                                               |
| **Resources**       | CiliumNetworkPolicy                                  |

### Task

Cilium does not run in the dojo cluster. Only its CRD is installed, so the API
server checks your policy against the schema, but nothing enforces it. The
scoring checks the spec. Use the Cilium docs.

Create the CiliumNetworkPolicy `egress-guard` in the namespace `edge`:

1. It applies to all Pods in `edge`.
2. Egress to the IP `169.254.169.254` on TCP port `80` is denied. Use a deny
   rule, so that no allow rule can open it again. Do not deny other ports.
3. Egress to the DNS Pods in `kube-system` (label `k8s-app=kube-dns`) on UDP
   and TCP port `53` is allowed.
4. Egress to all Pods in `edge` is allowed.
5. Egress to all addresses outside the cluster is allowed.

---

## Question 8 | CiliumNetworkPolicy for Ingress | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespaces**      | `ledger`, `ledger-api`, `legacy-zone`                |
| **Resources**       | CiliumNetworkPolicy                                  |

### Task

As in Question 7, only the CRD of Cilium is installed. The scoring checks the
spec.

The Deployment `db` in `ledger` has Pods with the label `app=db`. The
Deployment `api` in `ledger-api` and the Deployment `batch` in `legacy-zone`
both have Pods with the label `app=api`.

Create the CiliumNetworkPolicy `db-ingress` in the namespace `ledger`:

1. It applies only to the Pods with the label `app=db`.
2. Ingress from the Pods with the label `app=api` in the namespace
   `ledger-api` is allowed, only on TCP port `5432`.
3. Ingress from the local node (the `host` entity) is allowed on all ports,
   for health checks.
4. Ingress from all Pods in the namespace `legacy-zone` is denied with a deny
   rule.

---

## Question 9 | Falco Rules from Scratch | 10 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 10                                                   |
| **CKS Domain**      | Monitoring, Logging and Runtime Security             |
| **CKS Weight**      | 20%                                                  |
| **Namespaces**      | `falco`, `falco-lab4`                                |
| **Resources**       | Helm release `falco`, Deployment `keystore`          |
| **File to create**  | `./exam/course/9/alerts.log`                         |

### Task

Falco runs in the namespace `falco`. It was installed with Helm as the release
`falco` (chart `falcosecurity/falco`, version `9.2.2`). The Pod of the
Deployment `keystore` in `falco-lab4` keeps a key at `/srv/keys/signing.key`.

Add two custom rules through the Helm values (`customRules`). Keep the
existing Helm values.

1. Rule `Key file read in container`:
   - It fires when a process in a container opens a file below `/srv/keys/`
     for reading. It must not fire for processes on the host.
   - Priority `WARNING`.
   - Output: the event time, the container ID, the Pod name and the file
     name, separated by commas, with no spaces. Example:
     `12:01:02.123456789,8e1c2a3b4d5f,keystore-5d8f9c7b6-abcde,/srv/keys/signing.key`
2. Rule `Signal sent in container`:
   - It fires when a process in a container sends a signal with the `kill`
     system call. It must also fire for the shell builtin `kill`, which starts
     no new process.
   - Priority `NOTICE`.
   - Output: the event time, the container ID, the Pod name and the process
     name, separated by commas, with no spaces.
3. Trigger both rules in the Pod of `keystore`. Save one alert line of each
   rule from the Falco logs to `./exam/course/9/alerts.log` (two lines).

Falco can append its own fields to the output. That is OK.

---

## Question 10 | Audit Policy in the Right Order | 9 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 9                                                    |
| **CKS Domain**      | Monitoring, Logging and Runtime Security             |
| **CKS Weight**      | 20%                                                  |
| **Node**            | `cks-dojo`                                           |
| **Namespace**       | `audit-lab4`                                         |
| **File to change**  | `./exam/course/10/policy.yaml`                       |

### Task

A colleague wrote the audit policy `./exam/course/10/policy.yaml`. It logs
every request at the `Metadata` level. Fix it, so that it does the following,
highest priority first:

1. Do not log the stage `RequestReceived` for any request.
2. Log requests on `secrets` in all namespaces at the `Metadata` level.
3. Log all other requests in the namespace `audit-lab4` at the
   `RequestResponse` level.
4. Log nothing else.

Then, on the control-plane node (`minikube ssh -p cks-dojo -n cks-dojo`, then
`sudo -i`):

1. Copy the fixed policy to `/etc/kubernetes/audit/policy.yaml`.
2. kube-apiserver must run with these flags, plus the volume mounts that they
   need. kube-apiserver can already have audit flags from exam 1 or exam 2.
   Then change them.
   - `--audit-policy-file=/etc/kubernetes/audit/policy.yaml`
   - `--audit-log-path=/var/log/kubernetes/audit/audit.log`
   - `--audit-log-maxbackup=1`
   - `--audit-log-maxsize=20`
3. When kube-apiserver runs with the new policy, empty the log file. Then it
   holds only entries of the new policy.
