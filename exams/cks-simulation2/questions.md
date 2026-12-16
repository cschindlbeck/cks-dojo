# Birds

> **Total Score**: 153 points | **Passing Score**: 67% (103 points)
>
> Duration: 120 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/.

---

## Question 1 | Block Cloud Metadata Access | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Cluster Setup                                |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `heron`                                      |
| **Resources**       | NetworkPolicies                              |
| **File to create**  | `./exam/course/1/netpol.yaml`                |

### Task

The Pods in `heron` must not reach the cloud metadata endpoint
`169.254.169.254`. All other traffic must keep working.

1. Create a NetworkPolicy `deny-metadata` in `heron`. It applies to all
   Pods and allows all egress traffic, except to `169.254.169.254/32`. It must
   not restrict ingress traffic.
2. Pods with the label `role=metadata-reader` still need the metadata endpoint.
   Create a NetworkPolicy `allow-metadata` that allows egress from these Pods
   to `169.254.169.254/32`.
3. Save both NetworkPolicies to `./exam/course/1/netpol.yaml`.

---

## Question 2 | Ingress with TLS | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Setup                                |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `kestrel`                                    |
| **Resources**       | Secret `shop-tls`, Ingress `shop`            |
| **File to create**  | `./exam/course/2/ingress.yaml`               |

### Task

The Service `shop-svc` (port 80) in `kestrel` must only be published over
HTTPS. A certificate and key for the host `shop.cks.local` are in
`./exam/course/2/tls.crt` and `./exam/course/2/tls.key`.

1. Create a TLS Secret `shop-tls` in `kestrel` from these two files.
2. Create an Ingress `shop` in `kestrel` for host `shop.cks.local` that
   sends path `/` (pathType `Prefix`) to `shop-svc` on port 80, and terminates
   TLS for this host with the Secret `shop-tls`.
3. Add the annotation `nginx.ingress.kubernetes.io/force-ssl-redirect: "true"`
   to the Ingress, so that plain HTTP requests get redirected to HTTPS.
4. Save the Ingress to `./exam/course/2/ingress.yaml`.

The cluster has no Ingress controller. You do not need to test the Ingress.

---

## Question 3 | Quarantine a Tampered Binary | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Setup                                |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | -                                            |
| **Node**            | `cks-dojo-m02`                               |
| **File to use**     | `./exam/course/3/release-sha512.txt`         |
| **File to create**  | `./exam/course/3/quarantine.sha512`          |

### Task

An automation installs each binary in `/opt/cks/binaries/` on the worker node
`cks-dojo-m02` (`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`).
The release SHA512 checksums of these binaries are in
`./exam/course/3/release-sha512.txt`. The security team wants to analyse each
binary that changed after the release. Do not delete these binaries.

1. Move each binary in `/opt/cks/binaries/` whose checksum does not match to
   `/opt/cks/quarantine/` on the same node. Keep its file name.
2. Only root can open `/opt/cks/quarantine/`: owner `root`, mode `700`.
3. Write the SHA512 checksum of each quarantined binary to
   `./exam/course/3/quarantine.sha512`, in the output format of `sha512sum`:
   the checksum, two spaces and the file name, for example `kube-proxy`.
4. The binaries that match stay in `/opt/cks/binaries/`, unchanged.

---

## Question 4 | User Certificate with a CSR | 8 points

|                     |                                                                                           |
| ------------------- | ----------------------------------------------------------------------------------------- |
| **Points**          | 8                                                                                         |
| **CKS Domain**      | Cluster Hardening                                                                         |
| **CKS Weight**      | 15%                                                                                       |
| **Namespace**       | `osprey`                                                                                  |
| **Resources**       | CertificateSigningRequest `jane`, Role, RoleBinding                                       |
| **Files to create** | `./exam/course/4/jane.key`, `./exam/course/4/jane.crt`, `./exam/course/4/jane.kubeconfig` |

### Task

The new developer `jane` needs read access to Pods in namespace `osprey`.

1. Create a private key `./exam/course/4/jane.key` and a certificate signing
   request for the common name `jane`.
2. Create a Kubernetes CertificateSigningRequest named `jane` with the signer
   `kubernetes.io/kube-apiserver-client`, approve it, and save the issued
   certificate to `./exam/course/4/jane.crt`.
3. Create a Role `pod-reader` and a RoleBinding `jane-pod-reader` in
   `osprey`, so that `jane` can `get`, `list` and `watch` Pods there and do
   nothing else.
4. Create a kubeconfig `./exam/course/4/jane.kubeconfig` for user `jane` that
   uses the key and the certificate and connects to the `cks-dojo` cluster.
   `kubectl --kubeconfig ./exam/course/4/jane.kubeconfig -n osprey get pods`
   must work.

---

## Question 5 | Bound ServiceAccount Token | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Hardening                            |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `puffin`                                     |
| **Resources**       | Deployment `vault-agent`                     |
| **File to create**  | -                                            |

### Task

The Deployment `vault-agent` in `puffin` uses the ServiceAccount
`vault-agent`. It sends its token only to a Vault server, never to the
Kubernetes API.

1. Change the Deployment so that the default ServiceAccount token is not
   mounted into the Pod anymore.
2. Mount a projected ServiceAccount token instead, at
   `/var/run/secrets/vault/vault-token`. The token must have the audience
   `vault` and an expiry of `3600` seconds. Mount the volume read-only.
3. The Pod must be Running.

---

## Question 6 | RBAC Privilege Escalation | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Cluster Hardening                            |
| **CKS Weight**      | 15%                                          |
| **Namespace**       | `magpie`                                     |
| **Resources**       | Role `app-manager`                           |
| **File to create**  | -                                            |

### Task

The ServiceAccount `app-manager` in `magpie` deploys applications. A review
found that its Role `app-manager` allows more than that: it lets the
ServiceAccount escalate its own rights or read data of other applications.

Change the Role `app-manager` so that the ServiceAccount:

- can still do everything with `deployments` in `magpie`,
- can still `get`, `list` and `watch` Pods in `magpie`,
- can no longer read Secrets, open a shell in Pods (`pods/exec`), or create or
  change Roles and RoleBindings.

Do not change the RoleBinding, and do not create new RBAC objects.

---

## Question 7 | SUID Binary and File Permissions | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | -                                            |
| **File to create**  | `./exam/course/7/suid.txt`                   |

### Task

Two findings are open for the worker node `cks-dojo-m02`
(`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`):

1. Somebody placed a file with the SUID bit set below `/usr/local/`. Find it
   and delete it. Write its full path to `./exam/course/7/suid.txt`.
2. The kubelet config file `/var/lib/kubelet/config.yaml` can be written by
   every user. Set its permissions to `600`. It must stay owned by `root`, and
   kubelet must keep running.

---

## Question 8 | Host User Accounts | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | System Hardening                             |
| **CKS Weight**      | 10%                                          |
| **Namespace**       | -                                            |
| **File to create**  | `./exam/course/8/account.txt`                |

### Task

An audit of the worker node `cks-dojo-m02`
(`minikube ssh -p cks-dojo -n cks-dojo-m02`, then `sudo -i`) found two problems with local
user accounts:

1. Besides `root`, a second account has the UID `0`. Delete this account.
   Write its name to `./exam/course/8/account.txt`.
2. The account `ci-agent` can run every command as root through `sudo` without
   a password. Remove these sudo rights. Keep the account.

Do not change the sudo rights of the `docker` user. minikube needs them.

---

## Question 9 | Comply with the Restricted Pod Security Standard | 9 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 9                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `egret`                                      |
| **Resources**       | Deployment `legacy-api`                      |
| **File to create**  | `./exam/course/9/legacy-api.yaml`            |

### Task

The namespace `egret` enforces the `restricted` Pod Security Standard.
The Deployment `legacy-api` in it has no running Pods, because admission
rejects them.

1. Change `legacy-api` so that both replicas run. Do not change the namespace
   labels, the image or the command.
2. The container must run as UID `1000`. The app does not need the host logs
   volume.
3. Save the final Deployment manifest to `./exam/course/9/legacy-api.yaml`.

---

## Question 10 | Container Capabilities | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `wren`                                       |
| **Resources**       | Deployment `edge-proxy`                      |
| **File to create**  | -                                            |

### Task

The Deployment `edge-proxy` in `wren` runs nginx in a privileged container
with extra Linux capabilities. nginx does not need any of this.

1. The container must not be privileged, and `allowPrivilegeEscalation` must
   be `false`.
2. Drop all capabilities. Then add back only the few capabilities that nginx
   needs. The nginx error log in the container logs names each failing
   operation.
3. nginx must run and serve its start page on port 80.

---

## Question 11 | Secret Access with resourceNames | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `robin`                                      |
| **Resources**       | Secrets, Role, RoleBinding                   |
| **File to create**  | -                                            |

### Task

Namespace `robin` holds the Secrets `app-token`, `db-root` and
`tls-key`, and the ServiceAccount `token-reader`.

1. Create a Role `token-reader` and a RoleBinding `token-reader` in
   `robin`. The ServiceAccount `token-reader` may only `get` the Secret
   `app-token`. It must not read or list any other Secret.
2. Make the Secret `app-token` immutable. Do not change its data.

---

## Question 12 | Find Pods that Violate the Baseline Standard | 8 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 8                                            |
| **CKS Domain**      | Minimize Microservice Vulnerabilities        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `pelican`                                    |
| **Resources**       | Pods, Namespace label                        |
| **File to create**  | `./exam/course/12/violations.txt`            |

### Task

The namespace `pelican` runs six Pods. The team wants to enforce the
`baseline` Pod Security Standard there.

1. Find every Pod in `pelican` that violates the `baseline` standard.
   Write their names, one per line, to `./exam/course/12/violations.txt`.
2. Delete these Pods. Keep the compliant Pods.
3. Label the namespace so that it enforces the `baseline` standard.

---

## Question 13 | Pin an Image by Digest | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Supply Chain Security                        |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `finch`                                      |
| **Resources**       | Deployment `pinned-web`                      |
| **File to create**  | `./exam/course/13/digest.txt`                |

### Task

The Deployment `pinned-web` in `finch` uses the image `nginx:1.25-alpine`.
A tag can be moved to another image later. A digest cannot.

1. Find the digest (`sha256:...`) of the image `nginx:1.25-alpine` that the
   cluster uses. Write it to `./exam/course/13/digest.txt`.
2. Change `pinned-web` to use the image by this digest, in the form
   `nginx@sha256:...`. The Pod must be Running.

---

## Question 14 | Scan Running Workloads | 9 points

|                     |                                                                         |
| ------------------- | ----------------------------------------------------------------------- |
| **Points**          | 9                                                                       |
| **CKS Domain**      | Supply Chain Security                                                   |
| **CKS Weight**      | 20%                                                                     |
| **Namespace**       | `plover`                                                                |
| **Resources**       | Deployments `web-legacy`, `proxy-old`, `sidecar`                        |
| **Files to create** | `./exam/course/14/httpd-report.json`, `./exam/course/14/vulnerable.txt` |

### Task

Three Deployments run in `plover`.

1. Scan the image of each Deployment with `trivy` for `CRITICAL`
   vulnerabilities.
2. Save the JSON report of the image `httpd:2.4.39` to
   `./exam/course/14/httpd-report.json`.
3. Scale every Deployment whose image has at least one `CRITICAL`
   vulnerability to 0 replicas. Do not change the other Deployments.
4. Write the names of the scaled Deployments, one per line, to
   `./exam/course/14/vulnerable.txt`.

---

## Question 15 | Deny the latest Tag | 8 points

|                     |                                                             |
| ------------------- | ----------------------------------------------------------- |
| **Points**          | 8                                                           |
| **CKS Domain**      | Supply Chain Security                                       |
| **CKS Weight**      | 20%                                                         |
| **Namespace**       | `starling`                                                  |
| **Resources**       | ValidatingAdmissionPolicy, ValidatingAdmissionPolicyBinding |
| **File to create**  | `./exam/course/15/policy.yaml`                              |

### Task

In namespace `starling`, every image must name a fixed version.

1. Create a ValidatingAdmissionPolicy `deny-latest-tag` that rejects a Pod if
   one of its containers or init containers uses an image that:
   - has the tag `latest`, or
   - has no tag and no digest (for example `nginx`).

   Images with a digest (`nginx@sha256:...`) are allowed.
2. Create a ValidatingAdmissionPolicyBinding `deny-latest-tag-binding` that
   denies with this policy only in namespace `starling`.
3. Save both objects to `./exam/course/15/policy.yaml`.

---

## Question 16 | Scan an SBOM | 7 points

|                     |                                                                                                                |
| ------------------- | -------------------------------------------------------------------------------------------------------------- |
| **Points**          | 7                                                                                                              |
| **CKS Domain**      | Supply Chain Security                                                                                          |
| **CKS Weight**      | 20%                                                                                                            |
| **Namespace**       | -                                                                                                              |
| **Files to create** | `./exam/course/16/nginx.cdx.json`, `./exam/course/16/sbom-scan.json`, `./exam/course/16/critical-packages.txt` |

### Task

1. Create an SBOM in CycloneDX JSON format for the image `nginx:1.25-alpine`
   with `trivy`. Save it to `./exam/course/16/nginx.cdx.json`.
2. Scan this SBOM file (not the image) with `trivy` for vulnerabilities. Save
   the JSON report to `./exam/course/16/sbom-scan.json`.
3. Write the names of all packages that have at least one `CRITICAL`
   vulnerability in this report to `./exam/course/16/critical-packages.txt`:
   one name per line, sorted, without duplicates.

---

## Question 17 | Audit Policy | 9 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 9                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `raven`                                      |
| **File to create**  | `./exam/course/17/policy.yaml`               |

### Task

Turn on audit logging on the control-plane node
(`minikube ssh -p cks-dojo -n cks-dojo`, then `sudo -i`) with a policy that follows these
rules, in this order of priority:

- Do not log the stage `RequestReceived` for any request.
- Log `create` and `delete` requests on `pods` in namespace `raven` at the
  `RequestResponse` level.
- Log requests on `secrets` in all namespaces at the `Metadata` level only, so
  that no Secret data gets into the log.
- Log all other requests at the `Metadata` level.

Then:

1. Save the policy to `./exam/course/17/policy.yaml` and copy it onto the
   control-plane node at `/etc/kubernetes/audit/policy.yaml`.
2. Configure kube-apiserver with
   `--audit-policy-file=/etc/kubernetes/audit/policy.yaml`,
   `--audit-log-path=/var/log/kubernetes/audit/audit.log`,
   `--audit-log-maxbackup=2` and `--audit-log-maxsize=50`, and the volume
   mounts it needs.
3. Confirm that kube-apiserver runs again and writes the log.

---

## Question 18 | Falco Custom Rule | 8 points

|                     |                                                                 |
| ------------------- | --------------------------------------------------------------- |
| **Points**          | 8                                                               |
| **CKS Domain**      | Monitoring, Logging and Runtime Security                        |
| **CKS Weight**      | 20%                                                             |
| **Namespace**       | `falco`, `owl`                                                  |
| **Files to create** | `./exam/course/18/alert.txt`, `./exam/course/18/deployment.txt` |

### Task

Falco runs in namespace `falco`. It was installed with Helm as release `falco`
(chart `falcosecurity/falco`). One of the Deployments in `owl` runs a
package manager inside its container, again and again.

1. Add a custom Falco rule `Package manager in container`. It fires when a
   process named `apk`, `apt`, `apt-get`, `yum`, `dnf` or `pip` starts in a
   container. Priority `WARNING`. Output:

   ```text
   Package manager run in container (user=%user.name container=%container.name image=%container.image.repository cmd=%proc.cmdline)
   ```

2. When the rule fires, save one alert line from the Falco logs to
   `./exam/course/18/alert.txt`.
3. Write the name of the Deployment that runs the package manager to
   `./exam/course/18/deployment.txt`.

---

## Question 19 | Investigate the Audit Log | 7 points

|                     |                                              |
| ------------------- | -------------------------------------------- |
| **Points**          | 7                                            |
| **CKS Domain**      | Monitoring, Logging and Runtime Security     |
| **CKS Weight**      | 20%                                          |
| **Namespace**       | `stork`                                      |
| **Resources**       | RoleBindings                                 |
| **File to create**  | `./exam/course/19/user.txt`                  |

### Task

The Secret `payment-key` in namespace `stork` was deleted. The audit log of
that time is in `./exam/course/19/audit.log`.

1. Find the user who successfully deleted the Secret `payment-key`. Write the
   user name to `./exam/course/19/user.txt`.
2. Delete the RoleBinding in `stork` that gives this user access. Do not change
   the other RoleBindings.

---

## Question 20 | Quarantine a Compromised Pod | 7 points

|                     |                                                                   |
| ------------------- | ----------------------------------------------------------------- |
| **Points**          | 7                                                                 |
| **CKS Domain**      | Monitoring, Logging and Runtime Security                          |
| **CKS Weight**      | 20%                                                               |
| **Namespace**       | `ibis`                                                            |
| **Resources**       | Deployments `web-a`, `web-b`, `web-c`, NetworkPolicy `quarantine` |
| **File to create**  | `./exam/course/20/deployment.txt`                                 |

### Task

The three Deployments in `ibis` serve HTTP on port 8080. The
container of one of them also opens a bind shell on TCP port `4444`.

1. Find this Deployment. Write its name to `./exam/course/20/deployment.txt`.
2. Create a NetworkPolicy `quarantine` in `ibis` that denies all
   ingress and all egress traffic for Pods with the label `quarantine=true`.
3. Add the label `quarantine=true` to the Pods of the compromised Deployment
   through its Pod template. Do not delete or scale the Deployment, and do not
   change the other two.

---
