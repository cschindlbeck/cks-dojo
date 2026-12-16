# Birds - Solutions

This document contains the solutions for all 20 questions of the Birds exam.
All commands run from the repo root. In the exam shell, `k` is `kubectl` with
the `cks-dojo` context.

---

## Question 1 | Block Cloud Metadata Access

**Solution:**

`./exam/course/1/netpol.yaml`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-metadata
  namespace: heron
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - ipBlock:
            cidr: 0.0.0.0/0
            except:
              - 169.254.169.254/32
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-metadata
  namespace: heron
spec:
  podSelector:
    matchLabels:
      role: metadata-reader
  policyTypes:
    - Egress
  egress:
    - to:
        - ipBlock:
            cidr: 169.254.169.254/32
```

```bash
k apply -f ./exam/course/1/netpol.yaml
```

**Explanation:** NetworkPolicies are additive. `deny-metadata` selects every
Pod, so egress is now limited to its rule, which is everything except the
metadata IP. `allow-metadata` adds a second allowed destination for the
`role=metadata-reader` Pods. Only `Egress` is in `policyTypes`, so ingress is
not touched. DNS keeps working, because the kube-dns Pod IPs are inside
`0.0.0.0/0`.

---

## Question 2 | Ingress with TLS

**Solution:**

```bash
k -n kestrel create secret tls shop-tls \
  --cert=./exam/course/2/tls.crt --key=./exam/course/2/tls.key
```

`./exam/course/2/ingress.yaml`:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop
  namespace: kestrel
  annotations:
    nginx.ingress.kubernetes.io/force-ssl-redirect: "true"
spec:
  tls:
    - hosts:
        - shop.cks.local
      secretName: shop-tls
  rules:
    - host: shop.cks.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: shop-svc
                port:
                  number: 80
```

```bash
k apply -f ./exam/course/2/ingress.yaml
```

**Explanation:** `kubectl create secret tls` makes a Secret of type
`kubernetes.io/tls` with the keys `tls.crt` and `tls.key`. The `tls` section
of the Ingress tells the controller which certificate to serve for which host.
`force-ssl-redirect` makes ingress-nginx answer plain HTTP with a redirect,
also when the controller terminates TLS behind a load balancer.

---

## Question 3 | Quarantine a Tampered Binary

**Solution:**

Copy the checksum file to the node and let `sha512sum -c` compare all files:

```bash
minikube cp -p cks-dojo ./exam/course/3/release-sha512.txt cks-dojo-m02:/tmp/release-sha512.txt
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
cd /opt/cks/binaries
sha512sum -c /tmp/release-sha512.txt
# kubeadm: OK
# kubectl: FAILED
# kubelet: OK
install -d -o root -g root -m 700 /opt/cks/quarantine
mv kubectl /opt/cks/quarantine/
cd /opt/cks/quarantine
sha512sum kubectl > /tmp/quarantine.sha512
exit
exit
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat /tmp/quarantine.sha512 > ./exam/course/3/quarantine.sha512
```

**Explanation:**

- The release page of Kubernetes publishes a SHA512 checksum for each binary.
  A binary with another checksum changed after the release. It must not run
  on a node, but it is evidence: move it, do not delete it.
- `install -d` creates the directory with owner, group and mode in one step.
  With `mkdir` and `chmod`, the directory is open for a short time.
- `sha512sum` prints the checksum, two spaces and the path as you gave it.
  Run it inside the directory, so that the line holds only the file name.
- `sha512sum -c` reads lines in this format and checks each file. Without
  `-c`, compare by hand: never by eye, use `grep` with the full checksum.

---

## Question 4 | User Certificate with a CSR

**Solution:**

```bash
cd ./exam/course/4
openssl genrsa -out jane.key 2048
openssl req -new -key jane.key -subj "/CN=jane" -out jane.csr

cat <<EOF | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: jane
spec:
  request: $(base64 < jane.csr | tr -d '\n')
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages:
    - client auth
EOF

k certificate approve jane
k get csr jane -o jsonpath='{.status.certificate}' | base64 -d > jane.crt

k -n osprey create role pod-reader --verb=get,list,watch --resource=pods
k -n osprey create rolebinding jane-pod-reader --role=pod-reader --user=jane
```

Build the kubeconfig from the server and CA of the current context:

```bash
SERVER=$(k config view --minify -o jsonpath='{.clusters[0].cluster.server}')
k config view --raw --minify --flatten \
  -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ca.crt

kubectl config --kubeconfig jane.kubeconfig set-cluster cks-dojo \
  --server="$SERVER" --certificate-authority=ca.crt --embed-certs
kubectl config --kubeconfig jane.kubeconfig set-credentials jane \
  --client-key=jane.key --client-certificate=jane.crt --embed-certs
kubectl config --kubeconfig jane.kubeconfig set-context jane \
  --cluster=cks-dojo --user=jane --namespace=osprey
kubectl config --kubeconfig jane.kubeconfig use-context jane

kubectl --kubeconfig jane.kubeconfig -n osprey get pods
kubectl --kubeconfig jane.kubeconfig auth whoami
cd -
```

**Explanation:** For client certificates, Kubernetes takes the user name from
the common name (CN) and the groups from the organization (O) fields. The
signer `kubernetes.io/kube-apiserver-client` issues certificates that the API
server accepts for client authentication. A certificate only authenticates
the user. RBAC still decides what `jane` may do.

---

## Question 5 | Bound ServiceAccount Token

**Solution:**

```bash
k -n puffin edit deployment vault-agent
```

```yaml
spec:
  template:
    spec:
      serviceAccountName: vault-agent
      automountServiceAccountToken: false
      containers:
        - name: agent
          image: busybox:1.36
          command: ["sleep", "3600"]
          volumeMounts:
            - name: vault-token
              mountPath: /var/run/secrets/vault
              readOnly: true
      volumes:
        - name: vault-token
          projected:
            sources:
              - serviceAccountToken:
                  audience: vault
                  expirationSeconds: 3600
                  path: vault-token
```

Check it:

```bash
k -n puffin exec deploy/vault-agent -- ls /var/run/secrets/vault
k -n puffin exec deploy/vault-agent -- ls /var/run/secrets/kubernetes.io/serviceaccount
# ls: /var/run/secrets/kubernetes.io/serviceaccount: No such file or directory
```

**Explanation:** A projected ServiceAccount token is bound to the Pod, expires,
and is valid only for its audience. The API server rejects a token with the
audience `vault`, so a stolen token cannot be used against the Kubernetes API.
kubelet rotates the token before it expires.

---

## Question 6 | RBAC Privilege Escalation

**Solution:**

```bash
k -n magpie edit role app-manager
```

```yaml
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["*"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch"]
```

Check it:

```bash
SA=system:serviceaccount:magpie:app-manager
k auth can-i get secrets -n magpie --as $SA                       # no
k auth can-i create pods --subresource=exec -n magpie --as $SA    # no
k auth can-i create rolebindings -n magpie --as $SA               # no
k auth can-i update deployments.apps -n magpie --as $SA           # yes
```

**Explanation:** `bind` and `escalate` on Roles, or `create` on RoleBindings,
let a subject give itself any permission in the namespace. `pods/exec` gives a
shell in every container, and with it the files and tokens of other apps.
`get` on Secrets reads the credentials of the other applications.

---

## Question 7 | SUID Binary and File Permissions

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
```

```bash
sudo find /usr/local -xdev -perm -4000 -type f
# /usr/local/sbin/sys-health
ls -l /usr/local/sbin/sys-health     # -rwsr-xr-x root root
sudo rm /usr/local/sbin/sys-health

sudo chmod 600 /var/lib/kubelet/config.yaml
sudo stat -c '%a %U:%G' /var/lib/kubelet/config.yaml   # 600 root:root
systemctl is-active kubelet
exit
```

```bash
echo /usr/local/sbin/sys-health > ./exam/course/7/suid.txt
```

**Explanation:** `sys-health` is a SUID root copy of `find`. Any user could
run `sys-health . -exec /bin/sh -p \;` and get a root shell. The CIS benchmark
asks for mode 600 or stricter on the kubelet config file, because a user who
can write it can turn off kubelet authentication.

---

## Question 8 | Host User Accounts

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
```

```bash
awk -F: '$3 == 0' /etc/passwd
# root:x:0:0:root:/root:/bin/bash
# sysbackup:x:0:0::/root:/bin/bash

sudo userdel sysbackup
# userdel: user sysbackup is currently used by process 1
sudo userdel -f sysbackup

sudo grep -r ci-agent /etc/sudoers /etc/sudoers.d/
# /etc/sudoers.d/90-ci-agent:ci-agent ALL=(ALL) NOPASSWD: ALL
sudo rm /etc/sudoers.d/90-ci-agent
sudo -l -U ci-agent
# User ci-agent is not allowed to run sudo on cks-dojo-m02.
exit
```

```bash
echo sysbackup > ./exam/course/8/account.txt
```

**Explanation:** The kernel checks the UID, not the name. Every account with
UID 0 is root. `userdel` refuses because processes run as UID 0, and it cannot
tell them apart from root's. `-f` forces the removal. Without `-r`, it keeps
`/root`. Do not touch `/etc/sudoers.d/20-passwordless-sudo`: it gives the
`sudo` group, and with it the `docker` user of minikube, its rights.

---

## Question 9 | Comply with the Restricted Pod Security Standard

**Solution:**

See why the Pods are rejected:

```bash
k -n egret get events --field-selector reason=FailedCreate
```

`./exam/course/9/legacy-api.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: legacy-api
  namespace: egret
  labels:
    app: legacy-api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: legacy-api
  template:
    metadata:
      labels:
        app: legacy-api
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: api
          image: busybox:1.36
          command: ["sleep", "3600"]
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
```

```bash
k replace -f ./exam/course/9/legacy-api.yaml
k -n egret rollout status deploy/legacy-api
```

**Explanation:** `restricted` needs `runAsNonRoot`, `allowPrivilegeEscalation:
false`, `drop: ["ALL"]` (only `NET_BIND_SERVICE` may be added back), and a
`RuntimeDefault` or `Localhost` seccomp profile. It forbids `hostPath`
volumes. Admission checks the Pods, not the Deployment, so the Deployment is
accepted and its ReplicaSet fails to create Pods.

---

## Question 10 | Container Capabilities

**Solution:**

Drop all capabilities first and read the errors in the logs:

```bash
k -n wren edit deployment edge-proxy
k -n wren logs deploy/edge-proxy
# chown("/var/cache/nginx/client_temp", 101) failed (1: Operation not permitted)  -> CHOWN
# setgid(101) failed (1: Operation not permitted)                                 -> SETGID
# setuid(101) failed (1: Operation not permitted)                                 -> SETUID
```

Final container `securityContext`:

```yaml
securityContext:
  privileged: false
  allowPrivilegeEscalation: false
  capabilities:
    drop: ["ALL"]
    add: ["CHOWN", "SETGID", "SETUID"]
```

```bash
k -n wren exec deploy/edge-proxy -- wget -qO- http://127.0.0.1/ | head -4
```

**Explanation:** The nginx master runs as root. It changes the owner of its
cache directories (`CHOWN`) and starts the workers as user `nginx` (`SETGID`,
`SETUID`). Port 80 works without `NET_BIND_SERVICE` here, because containerd
allows unprivileged ports in the Pod network namespace. Adding it is fine too.

---

## Question 11 | Secret Access with resourceNames

**Solution:**

```bash
k -n robin create role token-reader --verb=get --resource=secrets --resource-name=app-token
k -n robin create rolebinding token-reader --role=token-reader \
  --serviceaccount=robin:token-reader
k -n robin patch secret app-token -p '{"immutable":true}'

SA=system:serviceaccount:robin:token-reader
k auth can-i get secret/app-token -n robin --as $SA   # yes
k auth can-i get secret/db-root -n robin --as $SA     # no
k auth can-i list secrets -n robin --as $SA           # no
```

**Explanation:** `resourceNames` limits a rule to named objects. It cannot
limit `list` or `watch` on a collection, so give only `get`. An immutable
Secret protects against changes by mistake. To change its data, delete and
create it again.

---

## Question 12 | Find Pods that Violate the Baseline Standard

**Solution:**

A server-side dry-run of the label shows every violating Pod:

```bash
k label --dry-run=server --overwrite ns pelican pod-security.kubernetes.io/enforce=baseline
# Warning: existing pods in namespace "pelican" violate the new PodSecurity enforce level "baseline:latest"
# Warning: debugger: privileged
# Warning: log-shipper: hostPath volumes
# Warning: metrics: seccompProfile
# Warning: monitor: host namespaces

printf '%s\n' debugger log-shipper metrics monitor > ./exam/course/12/violations.txt
k -n pelican delete pod debugger log-shipper metrics monitor
k label --overwrite ns pelican pod-security.kubernetes.io/enforce=baseline
```

**Explanation:** `baseline` forbids privileged containers, host namespaces,
`hostPath` volumes and the `Unconfined` seccomp profile. `cache` runs as root
and adds `NET_BIND_SERVICE`, which `baseline` allows. Enforcement does not
remove running Pods. It only rejects new Pods, so delete the violating Pods
yourself.

---

## Question 13 | Pin an Image by Digest

**Solution:**

The running Pod shows the digest that the node pulled:

```bash
k -n finch get pod -l app=pinned-web -o jsonpath='{.items[0].status.containerStatuses[0].imageID}'
# docker.io/library/nginx@sha256:516475cc...
```

Or ask the registry with `crane digest nginx:1.25-alpine`, or on a node with
`sudo crictl images --digests nginx`.

```bash
DIGEST=sha256:516475cc...   # the full value from above
echo "$DIGEST" > ./exam/course/13/digest.txt
k -n finch set image deploy/pinned-web nginx=nginx@$DIGEST
k -n finch rollout status deploy/pinned-web
```

**Explanation:** The digest is the hash of the image manifest. When somebody
pushes a new image with the same tag, a Pod that uses the digest still gets
the image that you checked.

---

## Question 14 | Scan Running Workloads

**Solution:**

```bash
k -n plover get deploy -o custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image

for img in httpd:2.4.39 nginx:1.19 registry.k8s.io/pause:3.10; do
  echo "$img: $(trivy image -q --severity CRITICAL --format json "$img" | jq '[.Results[]?.Vulnerabilities[]?] | length')"
done
# httpd:2.4.39: 59
# nginx:1.19: 42
# registry.k8s.io/pause:3.10: 0

trivy image -q --severity CRITICAL --format json -o ./exam/course/14/httpd-report.json httpd:2.4.39
k -n plover scale deploy web-legacy proxy-old --replicas=0
printf '%s\n' web-legacy proxy-old > ./exam/course/14/vulnerable.txt
```

**Explanation:** `--severity CRITICAL` filters the report. The numbers change
when the vulnerability database changes, but these old images always have
CRITICAL findings. `pause` has no OS packages, so trivy finds nothing.

---

## Question 15 | Deny the latest Tag

**Solution:**

`./exam/course/15/policy.yaml`:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: deny-latest-tag
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["pods"]
  variables:
    - name: images
      expression: >-
        object.spec.containers.map(c, c.image) +
        (has(object.spec.initContainers) ? object.spec.initContainers.map(c, c.image) : [])
  validations:
    - expression: >-
        variables.images.all(img,
          img.contains('@') ||
          (img.split('/')[img.split('/').size() - 1].contains(':') && !img.endsWith(':latest')))
      message: "Images must use a version tag or a digest, not 'latest' and not an empty tag."
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: deny-latest-tag-binding
spec:
  policyName: deny-latest-tag
  validationActions: ["Deny"]
  matchResources:
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: starling
```

```bash
k apply -f ./exam/course/15/policy.yaml
k -n starling run t1 --image=nginx --dry-run=server              # denied
k -n starling run t2 --image=nginx:latest --dry-run=server       # denied
k -n starling run t3 --image=nginx:1.25-alpine --dry-run=server  # allowed
```

**Explanation:** The tag check looks only at the last path part of the image,
so a registry port like `localhost:5000/app` does not count as a tag. A digest
(`@sha256:`) is always allowed. Without the init containers in the list, a Pod
could still run a `latest` image as an init container.

---

## Question 16 | Scan an SBOM

**Solution:**

```bash
cd ./exam/course/16
trivy image -q --format cyclonedx -o nginx.cdx.json nginx:1.25-alpine
trivy sbom -q --format json -o sbom-scan.json nginx.cdx.json
jq -r '.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL") | .PkgName' sbom-scan.json \
  | sort -u > critical-packages.txt
cat critical-packages.txt
cd -
```

**Explanation:** `trivy sbom` scans the package list in the SBOM. It does not
need the image, so a team can scan the SBOMs of all its images again each day
without pulling them. The list of packages depends on the date of the
vulnerability database.

---

## Question 17 | Audit Policy

**Solution:**

`./exam/course/17/policy.yaml`:

```yaml
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages:
  - RequestReceived
rules:
  - level: RequestResponse
    namespaces: ["raven"]
    verbs: ["create", "delete"]
    resources:
      - group: ""
        resources: ["pods"]
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets"]
  - level: Metadata
```

```bash
minikube ssh -p cks-dojo -n cks-dojo -- sudo mkdir -p /etc/kubernetes/audit /var/log/kubernetes/audit
minikube cp -p cks-dojo ./exam/course/17/policy.yaml cks-dojo:/etc/kubernetes/audit/policy.yaml
minikube ssh -p cks-dojo -n cks-dojo
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

Add the flags after `- kube-apiserver`:

```yaml
    - --audit-policy-file=/etc/kubernetes/audit/policy.yaml
    - --audit-log-path=/var/log/kubernetes/audit/audit.log
    - --audit-log-maxbackup=2
    - --audit-log-maxsize=50
```

Add to `volumeMounts`:

```yaml
    - mountPath: /etc/kubernetes/audit/policy.yaml
      name: audit-policy
      readOnly: true
    - mountPath: /var/log/kubernetes/audit/
      name: audit-log
```

Add to `volumes`:

```yaml
  - hostPath:
      path: /etc/kubernetes/audit/policy.yaml
      type: File
    name: audit-policy
  - hostPath:
      path: /var/log/kubernetes/audit/
      type: DirectoryOrCreate
    name: audit-log
```

Wait until kube-apiserver runs again, then check the log:

```bash
sudo crictl ps --name kube-apiserver
sudo tail -n2 /var/log/kubernetes/audit/audit.log
exit
```

**Explanation:** The first rule that matches a request sets its level, so the
specific rules come first. `Metadata` logs who did what on which object, but
not the request or response body, so Secret data never gets into the log.
`omitStages` at the top applies to all rules. If kube-apiserver does not come
back, look at `sudo crictl ps -a` and the logs in `/var/log/pods/`.

---

## Question 18 | Falco Custom Rule

**Solution:**

`falco-custom.yaml`:

```yaml
customRules:
  package-manager.yaml: |-
    - rule: Package manager in container
      desc: A package manager runs inside a container
      condition: spawned_process and container and proc.name in (apk, apt, apt-get, yum, dnf, pip)
      output: Package manager run in container (user=%user.name container=%container.name image=%container.image.repository cmd=%proc.cmdline)
      priority: WARNING
```

```bash
helm -n falco upgrade falco falcosecurity/falco --version 9.2.2 --reuse-values -f falco-custom.yaml
k -n falco rollout status ds/falco

k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 | grep "Package manager run in container"
# ... Warning Package manager run in container (user=root container=api image=docker.io/library/alpine cmd=apk info) ... k8s_pod_name=shop-api-...

k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 \
  | grep "Package manager run in container" | tail -n1 > ./exam/course/18/alert.txt
echo shop-api > ./exam/course/18/deployment.txt
```

**Explanation:** The chart writes `customRules` into the ConfigMap
`falco-rules` and loads it from `/etc/falco/rules.d`. `--reuse-values` keeps
the values of the first install (here the `modern_ebpf` driver). The alert
shows the Pod name. Its ReplicaSet and Deployment are in the owner references.

---

## Question 19 | Investigate the Audit Log

**Solution:**

```bash
jq -r 'select(.verb == "delete" and .objectRef.resource == "secrets"
  and .objectRef.namespace == "stork" and .objectRef.name == "payment-key")
  | [.requestReceivedTimestamp, .user.username, .responseStatus.code] | @tsv' ./exam/course/19/audit.log
# 2026-11-20T10:03:05.102345Z  contractor-7  403
# 2026-11-20T10:07:44.102345Z  dev-intern    200

echo dev-intern > ./exam/course/19/user.txt
k -n stork get rolebindings -o wide
k -n stork delete rolebinding intern-access
```

**Explanation:** Filter on all four fields. `ops-lead` deleted a Secret with
the same name in `stork-staging`, and `contractor-7` tried in `stork` but got
`403 Forbidden`. Only the response code 200 shows a successful delete.

---

## Question 20 | Quarantine a Compromised Pod

**Solution:**

```bash
for d in web-a web-b web-c; do
  echo "$d: $(k -n ibis exec deploy/$d -- netstat -tln | awk 'NR > 2 {print $4}' | tr '\n' ' ')"
done
# web-a: :::8080
# web-b: :::8080 :::4444
# web-c: :::8080

k -n ibis exec deploy/web-b -- ps
# ... nc -lk -p 4444 -e /bin/sh

echo web-b > ./exam/course/20/deployment.txt
```

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: quarantine
  namespace: ibis
spec:
  podSelector:
    matchLabels:
      quarantine: "true"
  policyTypes:
    - Ingress
    - Egress
```

```bash
k -n ibis patch deployment web-b \
  -p '{"spec":{"template":{"metadata":{"labels":{"quarantine":"true"}}}}}'
k -n ibis rollout status deploy/web-b
```

**Explanation:** A policy with both `policyTypes` and no rules denies all
traffic for the Pods it selects. Keep the Pod for forensics instead of deleting
it. The label in the Pod template survives restarts. The selector of the
Deployment does not change, so the Deployment still owns the new Pod.
