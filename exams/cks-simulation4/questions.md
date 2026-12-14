# CKS Simulation 4

> **Total Score**: 115 points | **Passing Score**: 67% (78 points)
>
> Duration: 120 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/ (mirrors the real exam's /opt/course/N/ convention).
>
> This exam trains weak spots: node work with `sudo -i`, kube-bench, Docker, Secret encoding, CiliumNetworkPolicy, Falco rule syntax, audit policies, Falco as a plain binary, NetworkPolicies that must work end to end, checksums, CSRs, etcdctl, strace and kernel modules. 17 questions in 120 minutes is the pace of the real exam.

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

---

## Question 11 | Falco on the Node | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Monitoring, Logging and Runtime Security             |
| **CKS Weight**      | 20%                                                  |
| **Node**            | `cks-dojo-m02`                                       |
| **Namespace**       | `shipyard`                                           |
| **File to create**  | `./exam/course/11/falco.log`                         |

### Task

Falco is installed on the worker node `cks-dojo-m02`. Use this Falco, not the
Falco in the namespace `falco` from Question 9. Open a root shell on the node:
`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`.

Some Pods in the namespace `shipyard` read the file `/etc/shadow`. The Falco
default rule `Read sensitive file untrusted` detects this.

1. Change the output of this rule on the node. The output has these fields,
   separated by commas, with no spaces: the event time, the namespace, the Pod
   name, the user name and the file name. Example:
   `06:28:05.810640504,shipyard,app-6f7c9d8b5-x2kqp,root,/etc/shadow`
   Falco can append its own fields to the output. That is OK.
2. Run Falco for at least 30 seconds. Save the alerts of this rule for the
   namespace `shipyard` to `./exam/course/11/falco.log`, one alert per line,
   and no other lines. To copy a file from the node, run this from the repo
   root: `minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat <file> > ./exam/course/11/falco.log`
3. Scale the Deployments of these Pods to 0 replicas. Do not change the other
   Deployments in `shipyard`.

---

## Question 12 | NetworkPolicy Egress that Must Work | 9 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 9                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespaces**      | `atrium`, `atrium-core`, `atrium-ext`                |
| **Resources**       | Deployments `front-v1`, `front-v2`, NetworkPolicies  |

### Task

The Deployments `front-v1` and `front-v2` in `atrium` call the Service `core`
in `atrium-core` by the name `core.atrium-core`. The Service has the TCP ports
`2000`, `3000`, `4000` and `5000`. The Service `ext` in `atrium-ext` has the
same ports.

Create NetworkPolicies in `atrium`:

1. The Pods of `front-v1` can connect to `core` on port `3000`, and on no
   other port.
2. The Pods of `front-v2` can connect to `core` on ports `4000` and `5000`,
   and on no other port.
3. The Pods of `front-v1` and `front-v2` have no other egress, except DNS to
   `kube-system` on port `53`.
4. Other Pods in `atrium` are not affected.

The connections in 1 and 2 must work. Test them from the Pods. You can change
the Deployments in `atrium`. Do not change anything in `atrium-core`.

---

## Question 13 | Verify Downloaded Binaries | 3 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 3                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Node**            | `cks-dojo`                                           |

### Task

A colleague downloaded Kubernetes binaries to `/opt/cks/downloads/` on the
control-plane node `cks-dojo` (`minikube ssh -p cks-dojo -n cks-dojo`, then
`sudo -i`). These are the SHA512 checksums from the release page:

```text
kube-apiserver           c5e47796824ca300774c61da1db8e88f35acbe87bbc3c6aa63041417761441ea172a5547e81c0ac5785b31ede9353902c0f2a0ac843b1583322fd992c14eba0f
kube-controller-manager  9f0c44670deab923d455c5fd113f7e3a0f3ab10802c1430838f023228046815dc71d0ca3f41b00e18b319ac50eb7f9dcb802fed5bc29c44a06e22581e2acf41c
kube-proxy               b5bc500f4707ff4dc0e36cf0aab000642bd782053be5cd6a115eec75025d61a3f330cfd03d151ae580c9e1afc6685f57cb8e72a76a9bed8693dcb1445e0f6f18
kube-scheduler           1501ea1546b70a5fde34020de69d15afea82c6b40c7b7f82f46cdf332d3d2eceaaf17bdb7914cace463506917855d1af52fe626b0afd58d413b8a043f1cbdcdf
kubelet                  f6c7ff1d66bab4bb8df027a4702e87536371c7174f582a7d25b263c9b60f6f35aa3f6167c243e3069745ae3441e2938ac04ed12729023d46ae70a4aea5f9785e
```

Delete each binary whose checksum does not match. Keep the binaries that
match.

---

## Question 14 | Decode CertificateSigningRequests | 6 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 6                                                    |
| **CKS Domain**      | Cluster Hardening                                    |
| **CKS Weight**      | 15%                                                  |
| **Resources**       | CertificateSigningRequest `legacy-agent`             |
| **Files to use**    | `./exam/course/14/request.csr`, `./exam/course/14/csr.yaml` |
| **Files to create** | `./exam/course/14/legacy-agent-user`, `./exam/course/14/legacy-agent-group` |

### Task

1. The CertificateSigningRequest `legacy-agent` waits for approval. Write the
   user name that it requests (the common name, `CN`) to
   `./exam/course/14/legacy-agent-user`, and the group (the organization,
   `O`) to `./exam/course/14/legacy-agent-group`. Write only the values. Do
   not approve or deny the request.
2. `./exam/course/14/request.csr` is a certificate signing request in PEM
   format. Complete the template `./exam/course/14/csr.yaml`:
   - The name of the CertificateSigningRequest is the common name (`CN`) of
     the request.
   - `spec.request` is the content of `request.csr`, base64-encoded, on one
     line.
3. Create the CertificateSigningRequest from `csr.yaml`. Do not approve it.

---

## Question 15 | Read a Secret from etcd | 5 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 5                                                    |
| **CKS Domain**      | Minimize Microservice Vulnerabilities                |
| **CKS Weight**      | 20%                                                  |
| **Node**            | `cks-dojo`                                           |
| **Namespace**       | `etcd-lab4`                                          |
| **Files to create** | `./exam/course/15/keys`, `./exam/course/15/etcd-secret`, `./exam/course/15/password` |

### Task

`etcdctl` is installed on the control-plane node `cks-dojo`
(`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`). The kube-apiserver
manifest shows the certificate files that a client of etcd needs.

1. Write the etcd keys of all Secrets in the namespace `etcd-lab4` to
   `./exam/course/15/keys`, one key per line.
2. Read the Secret `db-root` in `etcd-lab4` directly from etcd. Save the
   output of `etcdctl get` (the key and the raw value) to
   `./exam/course/15/etcd-secret`.
3. Write the value of the key `password` of this Secret to
   `./exam/course/15/password`.

To copy a file from the node, run this from the repo root:
`minikube ssh -p cks-dojo -n cks-dojo -- sudo cat <file> > ./exam/course/15/<name>`

If etcd encryption at rest is on (exam 1, Question 10), the raw value starts
with `k8s:enc:` and does not show the password. Then read the password through
the API.

---

## Question 16 | Find the kill System Call | 6 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 6                                                    |
| **CKS Domain**      | Monitoring, Logging and Runtime Security             |
| **CKS Weight**      | 20%                                                  |
| **Node**            | `cks-dojo-m02`                                       |
| **Namespace**       | `night-shift`                                        |

### Task

The Pods in the namespace `night-shift` run on the worker node
`cks-dojo-m02`. An internal policy forbids the system call `kill`. Some
processes in these Pods use it.

Find the Pods that use `kill`, and scale their Deployments to 0 replicas. Do
not change the other Deployments.

`crictl` and `strace` are installed on the node
(`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`).

---

## Question 17 | Restrict Kernel Modules | 6 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 6                                                    |
| **CKS Domain**      | System Hardening                                     |
| **CKS Weight**      | 10%                                                  |
| **Node**            | `cks-dojo-m02`                                       |
| **File to create**  | `./exam/course/17/loaded-modules`                    |

### Task

The CIS benchmark asks to disable the kernel modules of network protocols that
the cluster does not use. Open a root shell on the worker node `cks-dojo-m02`:
`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`.

1. Write the names of all kernel modules that are loaded on the node to
   `./exam/course/17/loaded-modules`, one name per line. Write only the
   names, no header and no other columns. To copy a file from the node, run
   this from the repo root:
   `minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat <file> > ./exam/course/17/loaded-modules`
2. Make sure that `modprobe` cannot load the modules `dccp`, `rds` and `tipc`
   on this node. Create the file `/etc/modprobe.d/cks-hardening.conf`. For
   each module, add a `blacklist` line and an `install` line that runs
   `/bin/false`.
3. For each of the three modules, `modprobe -n -v <module>` must print
   `install /bin/false`. Do not remove other settings in `/etc/modprobe.d/`.

Do not load or unload kernel modules. The nodes of cks-dojo share the kernel
of your host.
