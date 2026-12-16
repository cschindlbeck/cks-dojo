# Jungle - Solutions

This document contains the solutions for all 20 questions of the Jungle exam.

---

## Question 1 | Audit Logging

**Solution:**

`./exam/course/1/audit-policy.yaml`:

```yaml
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: RequestResponse
    resources:
      - group: ""
        resources: ["secrets", "configmaps"]
  - level: Metadata
```

Copy it to the control-plane node and wire it into kube-apiserver:

```bash
minikube cp -p cks-dojo ./exam/course/1/audit-policy.yaml cks-dojo:/etc/kubernetes/audit-policy.yaml

minikube ssh -p cks-dojo -n cks-dojo -- sudo mkdir -p /var/log/kubernetes/audit

# Inspect the current manifest before editing - exact indentation/line order
# can vary slightly by Kubernetes version.
minikube ssh -p cks-dojo -n cks-dojo -- sudo cat /etc/kubernetes/manifests/kube-apiserver.yaml
```

Add these lines right after `- kube-apiserver` in the `command:` list, and add
matching `volumeMounts`/`volumes` entries for `/etc/kubernetes/audit-policy.yaml`
and `/var/log/kubernetes/audit`:

```yaml
    - --audit-policy-file=/etc/kubernetes/audit-policy.yaml
    - --audit-log-path=/var/log/kubernetes/audit/audit.log
```

Saving the manifest is enough - kubelet watches `/etc/kubernetes/manifests/` and
restarts the static pod automatically. Verify:

```bash
minikube ssh -p cks-dojo -n cks-dojo -- "ps aux | grep kube-apiserver"
minikube ssh -p cks-dojo -n cks-dojo -- "sudo tail -n5 /var/log/kubernetes/audit/audit.log"
```

**Explanation:** kube-apiserver is a static pod on kubeadm-based clusters
(including minikube), so editing its manifest under `/etc/kubernetes/manifests/`
and letting kubelet reconcile it is the standard way to change its flags -
there's no Deployment/Service to `kubectl edit`.

---

## Question 2 | NetworkPolicies for a Three-Tier App

**Solution:**

`./exam/course/2/netpol.yaml`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: okapi
spec:
  podSelector: {}
  policyTypes:
    - Ingress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api-from-web
  namespace: okapi
spec:
  podSelector:
    matchLabels:
      app: api
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: web
      ports:
        - protocol: TCP
          port: 8080
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: db-from-api
  namespace: okapi
spec:
  podSelector:
    matchLabels:
      app: db
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: api
      ports:
        - protocol: TCP
          port: 5432
```

```bash
kubectl --context cks-dojo apply -f ./exam/course/2/netpol.yaml
kubectl --context cks-dojo -n okapi exec deploy/web -- wget -q -T 3 -O- http://api:8080   # api
kubectl --context cks-dojo -n okapi exec deploy/api -- wget -q -T 3 -O- http://db:5432    # db
kubectl --context cks-dojo -n okapi exec deploy/web -- wget -q -T 3 -O- http://db:5432    # timeout
```

**Explanation:**

- `podSelector: {}` selects every Pod in the namespace. With the policy type
  `Ingress` and no `ingress` rules, it allows no ingress at all.
- NetworkPolicies add up. A Pod that a policy selects for ingress accepts
  only the traffic that at least one policy allows. So `api-from-web` opens
  exactly one path, and `web` still cannot reach `db`: no policy allows it.
- A `podSelector` in `from` without a `namespaceSelector` matches Pods in the
  namespace of the policy only.
- The policies limit ingress only. Egress, and with it DNS, stays open.

---

## Question 3 | RBAC Least Privilege

**Solution:**

`./exam/course/3/rbac.yaml`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: viewer-role
  namespace: tapir
rules:
  - apiGroups: [""]
    resources: ["pods", "configmaps"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: viewer-binding
  namespace: tapir
subjects:
  - kind: ServiceAccount
    name: viewer-bot
    namespace: tapir
roleRef:
  kind: Role
  name: viewer-role
  apiGroup: rbac.authorization.k8s.io
```

```bash
kubectl --context cks-dojo apply -f ./exam/course/3/rbac.yaml
```

Verify:

```bash
kubectl --context cks-dojo auth can-i get pods -n tapir --as=system:serviceaccount:tapir:viewer-bot        # yes
kubectl --context cks-dojo auth can-i create pods -n tapir --as=system:serviceaccount:tapir:viewer-bot     # no
kubectl --context cks-dojo auth can-i get secrets -n tapir --as=system:serviceaccount:tapir:viewer-bot     # no
```

**Explanation:** least privilege means listing only the exact resources and
verbs needed - `pods`/`configmaps` with read-only verbs - rather than a
built-in `view` ClusterRole, which would also grant access to secrets-adjacent
and other-namespace resources.

**Scoring note:** "cannot create pods" and "cannot get secrets" are true for any
ServiceAccount without a Role. They only count when viewer-bot can read pods or
configmaps.

---

## Question 4 | Kubelet Hardening

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat /var/lib/kubelet/config.yaml
```

Edit `authentication.anonymous.enabled` to `false` and `readOnlyPort` to `0`
(`setup.sh` puts both keys into the config), then:

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo systemctl restart kubelet
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat /var/lib/kubelet/config.yaml > ./exam/course/4/kubelet-config.yaml
```

**Explanation:** anonymous kubelet API access and the deprecated read-only port
(10255, unauthenticated) are common CIS benchmark findings; disabling both
forces every kubelet API caller through authenticated/authorized requests on
the secure port (10250).

**Note on this cluster:** this minikube profile's kubeadm-generated
`/var/lib/kubelet/config.yaml` ships with `authentication.anonymous.enabled:
false` and without `readOnlyPort` (so the port is off), unlike a typical
real-world/exam cluster. `setup.sh` deliberately sets
`authentication.anonymous.enabled: true` and `readOnlyPort: 10255` on
`cks-dojo-m02` before the exam starts, so this question presents the same
genuine hardening task a candidate would face on a real cluster.

---

## Question 5 | seccomp Enforcement

**Solution:**

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: seccomp-demo
  namespace: tiger
spec:
  securityContext:
    seccompProfile:
      type: Localhost
      localhostProfile: profiles/deny-chmod.json
  containers:
    - name: seccomp-demo
      image: busybox:1.36
      command: ["sleep", "3600"]
```

```bash
kubectl --context cks-dojo apply -f - <<'EOF'
# (the manifest above)
EOF

kubectl --context cks-dojo -n tiger exec seccomp-demo -- chmod 777 /tmp \
  > ./exam/course/5/seccomp-test.txt 2>&1
```

**Explanation:** `localhostProfile` is relative to
`/var/lib/kubelet/seccomp/`, so `profiles/deny-chmod.json` resolves to the file
installed by `setup.sh`. The profile's default action allows every syscall
except `chmod`/`fchmod`/`fchmodat`, which return `EPERM`.

---
## Question 6 | kube-bench Remediation

**Solution:**

```bash
kubectl --context cks-dojo apply -f ./exams/cks-simulation1/templates/kube-bench-job.yaml
kubectl --context cks-dojo wait --for=condition=complete job/kube-bench --timeout=120s
kubectl --context cks-dojo logs job/kube-bench > ./exam/course/6/kube-bench-report.txt
kubectl --context cks-dojo delete job kube-bench
```

Add `- --profiling=false` right after `- kube-apiserver` in
`/etc/kubernetes/manifests/kube-apiserver.yaml` on the control-plane node,
alongside the `--audit-*` flags from Question 1:

```bash
minikube ssh -p cks-dojo -n cks-dojo -- sudo cat /etc/kubernetes/manifests/kube-apiserver.yaml
# edit, keeping the existing --audit-policy-file / --audit-log-path lines
```

**Explanation:** `--profiling=false` disables the pprof HTTP endpoints, a
routine CIS benchmark finding since profiling exposes internal runtime data
and adds attack surface with no operational benefit in production.

---

## Question 7 | Harden a Running Deployment

**Solution:**

```bash
kubectl --context cks-dojo -n tiger get deploy invoice-worker -o yaml > ./exam/course/7/invoice-worker.yaml
```

Edit the Pod template in the file:

```yaml
    spec:
      terminationGracePeriodSeconds: 1
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        runAsGroup: 1000
      containers:
        - name: worker
          image: busybox:1.36
          command: ["sh", "-c", "mkdir -p /var/cache/invoices; while true; do date >>/var/cache/invoices/run.log; sleep 5; done"]
          securityContext:
            privileged: false
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          volumeMounts:
            - name: invoices
              mountPath: /var/cache/invoices
      volumes:
        - name: invoices
          emptyDir: {}
```

```bash
kubectl --context cks-dojo apply -f ./exam/course/7/invoice-worker.yaml
kubectl --context cks-dojo -n tiger rollout status deploy invoice-worker
kubectl --context cks-dojo -n tiger exec deploy/invoice-worker -- id   # uid=1000 gid=1000
kubectl --context cks-dojo -n tiger exec deploy/invoice-worker -- tail -n 1 /var/cache/invoices/run.log
kubectl --context cks-dojo -n tiger exec deploy/invoice-worker -- touch /x   # Read-only file system
```

**Explanation:**

- Remove `runAsUser: 0` from the container. A container value wins over the
  Pod value, so it would stay root. With `runAsNonRoot: true`, the kubelet
  then refuses to start the container (`CreateContainerConfigError`).
- Remove `capabilities.add` too. `drop: ["ALL"]` with `add: ["NET_ADMIN"]`
  still gives `NET_ADMIN`.
- `privileged: true` gives all capabilities and all devices of the node. It
  overrides most other settings, so it must go first.
- A read-only root filesystem blocks every write outside the volumes. The
  `emptyDir` gives the app one writable directory. It lives as long as the
  Pod. An `emptyDir` is writable for every user, so user 1000 can write to it.

---

## Question 8 | Pod Security Admission

**Solution:**

```bash
kubectl --context cks-dojo label namespace ocelot pod-security.kubernetes.io/enforce=restricted --overwrite

kubectl --context cks-dojo apply -f ./exams/cks-simulation1/templates/bad-pod.yaml
# expect: error validating ... violates PodSecurity "restricted:latest": ...
```

**Explanation:** Pod Security Admission is a built-in admission controller
(no extra installation) that enforces the Pod Security Standards per
namespace via labels. `restricted` forbids privileged containers, host
namespaces, and requires a hardened SecurityContext similar to Question 7's.

---

## Question 9 | Image Vulnerability Scanning

**Solution:**

```bash
trivy image node:14 --severity CRITICAL --format json -o ./exam/course/9/trivy-report.json
```

`./exam/course/9/deployment.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-supply-chain
  namespace: jaguar
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web-supply-chain
  template:
    metadata:
      labels:
        app: web-supply-chain
    spec:
      containers:
        - name: web-supply-chain
          image: node:20-alpine
          command: ["sleep", "3600"]
```

```bash
kubectl --context cks-dojo apply -f ./exam/course/9/deployment.yaml
```

**Explanation:** `node:14` is end-of-life and carries known CRITICAL CVEs;
trivy's report is the evidence that scanning happened, and the deployed image
tag is the evidence that the finding was acted on rather than ignored.

Without `command: ["sleep", "3600"]`, the container runs the default command
`node`. Without a terminal, `node` exits at once, and the Pod goes into
`CrashLoopBackOff`. Its phase stays `Running`, but it is never Ready. Check
with `kubectl -n jaguar rollout status deploy/web-supply-chain`.

---

## Question 10 | etcd Encryption at Rest

**Solution:**

Generate a random 32-byte key (aescbc accepts 16, 24 or 32 bytes, base64
encoded in the config):

```bash
head -c 32 /dev/urandom | base64
```

`./exam/course/10/encryption-config.yaml`:

```yaml
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources:
      - secrets
    providers:
      - aescbc:
          keys:
            - name: key1
              secret: <base64-encoded 32-byte key from above>
      - identity: {}
```

```bash
minikube ssh -p cks-dojo -n cks-dojo -- sudo mkdir -p /etc/kubernetes/enc
minikube cp -p cks-dojo ./exam/course/10/encryption-config.yaml cks-dojo:/etc/kubernetes/enc/encryption-config.yaml
minikube ssh -p cks-dojo -n cks-dojo -- sudo chmod 600 /etc/kubernetes/enc/encryption-config.yaml
```

Add `- --encryption-provider-config=/etc/kubernetes/enc/encryption-config.yaml`
right after `- kube-apiserver`, and a matching `volumeMounts`/`volumes` entry
for the `/etc/kubernetes/enc` directory, in
`/etc/kubernetes/manifests/kube-apiserver.yaml` on the control-plane node -
keep the `--audit-*` and `--profiling=false` flags from Questions 1 and 6.
An invalid key length or a missing mount makes kube-apiserver fail to start,
so check `crictl ps -a` / the container logs on the node if the API stays down.

```bash
kubectl --context cks-dojo create secret generic cks-secret --from-literal=password=SuperSecret123

ETCD_POD=$(kubectl --context cks-dojo -n kube-system get pods -l component=etcd -o jsonpath='{.items[0].metadata.name}')
kubectl --context cks-dojo -n kube-system exec "$ETCD_POD" -- etcdctl \
  --cacert=/var/lib/minikube/certs/etcd/ca.crt \
  --cert=/var/lib/minikube/certs/etcd/server.crt \
  --key=/var/lib/minikube/certs/etcd/server.key \
  get /registry/secrets/default/cks-secret | hexdump -C | head
# expect the value to start with k8s:enc:aescbc:v1:key1: and not contain "SuperSecret123" in plaintext
```

**Explanation:** without `--encryption-provider-config`, etcd stores Secret
values as plaintext (base64 is only the API representation, not what is
protecting them at rest). The `EncryptionConfiguration` tells kube-apiserver
to encrypt Secret values with the `aescbc` provider before writing them to
etcd; the `k8s:enc:` prefix in the raw etcd value is the evidence encryption
is active. (On this minikube cluster the etcd image has no shell and the etcd
certs live under `/var/lib/minikube/certs/etcd/`, hence the direct `etcdctl`
call above.) Only Secrets written after the change are encrypted - existing
ones must be rewritten (`kubectl get secrets -A -o json | kubectl replace -f -`).

---

## Question 11 | Falco Runtime Security

**Solution:**

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update
helm install falco falcosecurity/falco -n lemur --kube-context cks-dojo \
  --set tty=true --set driver.kind=modern_ebpf
kubectl --context cks-dojo -n lemur rollout status daemonset/falco --timeout=120s
```

Trigger the rule with an interactive shell in any running container, then
exit it again:

```bash
kubectl --context cks-dojo -n tiger exec -it deploy/invoice-worker -- sh
# / $ exit
```

Falco runs one pod per node and only the pod on the node hosting the
container logs the alert, so search all Falco pods:

```bash
kubectl --context cks-dojo -n lemur logs -l app.kubernetes.io/name=falco -c falco --tail=-1 \
  | grep "shell was spawned in a container" | tail -n1 \
  > ./exam/course/11/falco-alert.txt
```

**Explanation:** Falco ships with a default ruleset that flags interactive
shells inside containers as suspicious runtime behavior; capturing that
alert from its logs is the standard way to prove runtime detection is
actually working, not just installed. The rule is named "Terminal shell in
container"; the log line shows its output text ("A shell was spawned in a
container with an attached terminal ...") at `Notice` priority, so filter on
that text rather than on a severity such as "warning". The `-it` flags need a
real terminal: without a TTY no event is generated.

---

## Question 12 | ServiceAccount Token Hardening

**Solution:**

```bash
kubectl --context cks-dojo -n sloth patch serviceaccount default \
  -p '{"automountServiceAccountToken": false}'

kubectl --context cks-dojo -n sloth create serviceaccount token-app-sa

kubectl --context cks-dojo -n sloth patch deployment token-app \
  -p '{"spec":{"template":{"spec":{"serviceAccountName":"token-app-sa","automountServiceAccountToken":false}}}}'
```

Verify:

```bash
POD=$(kubectl --context cks-dojo -n sloth get pods -l app=token-app -o jsonpath='{.items[0].metadata.name}')
kubectl --context cks-dojo -n sloth exec "$POD" -- ls /var/run/secrets/kubernetes.io/serviceaccount
# expect: No such file or directory
```

**Explanation:** a new ServiceAccount mounts a token by default, so switching
to `token-app-sa` alone does not remove the token. Set
`automountServiceAccountToken: false` on the Pod spec (it wins over the
ServiceAccount setting) or on `token-app-sa` too. Setting it on the `default`
ServiceAccount protects every other Pod in the namespace that does not name a
ServiceAccount.

---

## Question 13 | Restrict API Access

**Solution:**

Find the bindings:

```bash
kubectl --context cks-dojo get clusterrolebindings -o wide | grep -E 'anonymous|unauthenticated|ci-bot'
# anonymous-view   ClusterRole/view            ...  system:anonymous
# ci-bot-admin     ClusterRole/cluster-admin   ...  gibbon/ci-bot
```

`system:public-info-viewer` also binds `system:unauthenticated`. It is a
`system:` default (version and health endpoints only), so keep it.

```bash
kubectl --context cks-dojo delete clusterrolebinding anonymous-view ci-bot-admin

kubectl --context cks-dojo -n gibbon create role ci-deployer \
  --verb=get,list,watch,create,update,patch,delete --resource=deployments.apps
kubectl --context cks-dojo -n gibbon create rolebinding ci-deployer \
  --role=ci-deployer --serviceaccount=gibbon:ci-bot
```

Verify:

```bash
kubectl --context cks-dojo auth can-i create deployments -n gibbon --as=system:serviceaccount:gibbon:ci-bot       # yes
kubectl --context cks-dojo auth can-i create clusterrolebindings --as=system:serviceaccount:gibbon:ci-bot     # no
kubectl --context cks-dojo auth can-i get secrets -n gibbon --as=system:serviceaccount:gibbon:ci-bot              # no
```

**Explanation:** `kubectl auth can-i --as=system:anonymous` does not work
here: the anonymous user may not create the SelfSubjectAccessReview that
`can-i` sends. Check the bindings instead, or send a SubjectAccessReview with
your admin context. On a real cluster you can also turn anonymous requests off
with `--anonymous-auth=false` on kube-apiserver, but this can break health
checks that call the API without credentials.

---

## Question 14 | Minimize Host OS Footprint

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02

sudo ss -ltnp | grep 9999
# LISTEN 0 5 0.0.0.0:9999 0.0.0.0:* users:(("cks-telemetry",pid=6266,fd=5))

systemctl status 6266          # the PID from above shows the unit
# ● cks-telemetry.service - CKS telemetry agent

systemctl cat cks-telemetry.service | grep ExecStart
# ExecStart=/usr/local/bin/cks-telemetry ...

sudo systemctl disable --now cks-telemetry.service
sudo rm /usr/local/bin/cks-telemetry
exit
```

```bash
echo cks-telemetry.service > ./exam/course/14/service.txt
```

**Explanation:** every service that listens on a port is attack surface.
`systemctl stop` alone is not enough: the unit has `Restart=always` and is
enabled, so it comes back after a reboot. `disable --now` stops it and removes
the boot link. Deleting the binary makes sure nothing else can start it.

---

## Question 15 | Secrets as Volumes

**Solution:**

```bash
kubectl --context cks-dojo -n gecko get secret db-credentials \
  -o jsonpath='{.data.password}' | base64 -d > ./exam/course/15/password.txt
```

Edit the Deployment (`kubectl edit`, or the JSON patch below): remove the
`env` entries that use `secretKeyRef`, and add a Secret volume.

```bash
kubectl --context cks-dojo -n gecko patch deployment db-client --type=json -p '[
  {"op":"remove","path":"/spec/template/spec/containers/0/env"},
  {"op":"add","path":"/spec/template/spec/volumes","value":[{"name":"db-credentials","secret":{"secretName":"db-credentials"}}]},
  {"op":"add","path":"/spec/template/spec/containers/0/volumeMounts","value":[{"name":"db-credentials","mountPath":"/etc/db-credentials","readOnly":true}]}
]'
```

The result in the Pod template:

```yaml
    spec:
      containers:
        - name: db-client
          image: busybox:1.36
          command: ["sleep", "3600"]
          volumeMounts:
            - name: db-credentials
              mountPath: /etc/db-credentials
              readOnly: true
      volumes:
        - name: db-credentials
          secret:
            secretName: db-credentials
```

**Explanation:** environment variables show up in `kubectl describe`-style
debug output, in `/proc/<pid>/environ`, in crash dumps and in child
processes. A Secret volume is a tmpfs file that only this container sees, and
the kubelet updates it when the Secret changes.

---

## Question 16 | Static Analysis of Dockerfile and Manifest

**Solution:**

`./exam/course/16/Dockerfile`: delete the `ENV API_TOKEN=...` line and change
`USER root` to `USER nobody`:

```dockerfile
FROM alpine:3.20
RUN apk add --no-cache curl
COPY run.sh /usr/local/bin/run.sh
USER nobody
CMD ["/usr/local/bin/run.sh"]
```

`./exam/course/16/deployment.yaml`: delete `hostPID: true` and change
`privileged: true` to `privileged: false`:

```yaml
    spec:
      containers:
        - name: app
          image: busybox:1.36
          command: ["sleep", "3600"]
          securityContext:
            runAsUser: 1000
            privileged: false
```

**Explanation:** an `ENV` value is stored in the image config, so everybody
who can pull the image can read the token (`docker inspect`). Pass secrets at
runtime instead. `USER root` makes the container run as root. In the
manifest, `privileged: true` gives the container all capabilities and access
to the host devices, and `hostPID: true` lets it see and signal every process
on the node. Tools such as kubesec or KubeLinter report these issues too.

---

## Question 17 | Permitted Image Registries

**Solution:**

`./exam/course/17/policy.yaml`:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: allowed-registries
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: ["v1"]
        operations: ["CREATE", "UPDATE"]
        resources: ["pods"]
  validations:
    - expression: >-
        object.spec.containers.all(c, c.image.startsWith('registry.k8s.io/')) &&
        (!has(object.spec.initContainers) ||
         object.spec.initContainers.all(c, c.image.startsWith('registry.k8s.io/')))
      message: "Only images from registry.k8s.io are allowed in this namespace."
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: allowed-registries-binding
spec:
  policyName: allowed-registries
  validationActions: [Deny]
  matchResources:
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: iguana
```

```bash
kubectl --context cks-dojo apply -f ./exam/course/17/policy.yaml
```

Verify with a server-side dry-run (it runs admission, but creates nothing):

```bash
kubectl --context cks-dojo -n iguana run t1 --image=nginx:1.25-alpine --dry-run=server
# ... denied request: ValidatingAdmissionPolicy 'allowed-registries' ... denied request
kubectl --context cks-dojo -n iguana run t2 --image=registry.k8s.io/pause:3.10 --dry-run=server
# pod/t2 created (server dry run)
```

**Explanation:** ValidatingAdmissionPolicy (GA since Kubernetes 1.30) checks
objects with CEL expressions inside kube-apiserver, without a webhook. The
policy says what to check, the binding says where and how (`Deny`, `Warn` or
`Audit`). Every namespace has the label `kubernetes.io/metadata.name`, so it
selects exactly one namespace. A `startsWith` on the full `registry.k8s.io/`
prefix with the slash also blocks look-alike hosts such as
`registry.k8s.io.evil.com`. The ImagePolicyWebhook admission plugin is the
older way to do this and needs an external webhook server.

---

## Question 18 | SBOM

**Solution:**

With trivy:

```bash
trivy image --format spdx-json --output ./exam/course/18/sbom.spdx.json alpine:3.20.3
```

Or with bom:

```bash
bom generate --image alpine:3.20.3 --format json --output ./exam/course/18/sbom.spdx.json
```

```bash
jq -r '.packages[] | select(.name == "busybox") | .versionInfo' ./exam/course/18/sbom.spdx.json \
  > ./exam/course/18/busybox-version.txt
cat ./exam/course/18/busybox-version.txt
# 1.36.1-r29
```

**Explanation:** an SBOM lists every package in an artifact with its version.
When a new CVE comes out, you search the SBOMs for the affected package and
version instead of scanning every image again. SPDX and CycloneDX are the two
common formats. trivy and bom both write SPDX JSON.

---

## Question 19 | Investigate a Suspicious Process

**Solution:**

Option 1, Falco (installed in Question 11). Its default rule "Read sensitive
file untrusted" fires when a process opens `/etc/shadow`:

```bash
kubectl --context cks-dojo -n lemur logs -l app.kubernetes.io/name=falco -c falco --tail=-1 \
  | grep /etc/shadow | tail -n3
```

The alert line names the container (ID and name). Map a container ID to its
Pod with `crictl ps` on the node where the Falco pod that logged it runs.

Option 2, look at what the containers run. All three run a script from a
ConfigMap that hides its command in base64:

```bash
kubectl --context cks-dojo -n mamba get cm -o yaml | grep 'echo '
for c in api-gateway report-worker cache-sync; do
  echo "$c: $(kubectl --context cks-dojo -n mamba get cm "$c-script" -o jsonpath='{.data.start\.sh}' \
    | grep -o 'echo [A-Za-z0-9+/=]*' | cut -d' ' -f2 | base64 -d)"
done
# cache-sync: cat /etc/shadow > /dev/null
```

Option 3 is Option 2 on the node (`minikube ssh -p cks-dojo -n <node>`, then
`sudo -i`): find the containers with `crictl ps`, then read each script with
`crictl exec <container-id> cat /opt/app/start.sh`. `crictl inspect` and
`crictl logs` do not help, because all three run `sh /opt/app/start.sh` and
log nothing. `ps -ef | grep shadow` does not help either: `cat` runs only a
few milliseconds every 5 seconds, so `ps` almost never sees it.

Then:

```bash
kubectl --context cks-dojo -n mamba scale deployment cache-sync --replicas=0
echo cache-sync > ./exam/course/19/deployment.txt
```

**Explanation:** scaling to 0 stops the attack and keeps the Deployment, its
ConfigMap and its history for the forensic analysis. Deleting it would destroy
evidence.

---

## Question 20 | Container Immutability

**Solution:**

nginx writes to `/var/cache/nginx` (temp files) and `/var/run` (PID file).
Give it `emptyDir` volumes for these two paths only:

```bash
kubectl --context cks-dojo -n panther patch deployment nginx-immutable --type=strategic -p '
spec:
  template:
    spec:
      containers:
        - name: nginx
          securityContext:
            readOnlyRootFilesystem: true
          volumeMounts:
            - name: cache
              mountPath: /var/cache/nginx
            - name: run
              mountPath: /var/run
      volumes:
        - name: cache
          emptyDir: {}
        - name: run
          emptyDir: {}
'
kubectl --context cks-dojo -n panther rollout status deployment nginx-immutable
```

Verify:

```bash
kubectl --context cks-dojo -n panther exec deploy/nginx-immutable -- wget -qO- http://127.0.0.1/ | head -4
kubectl --context cks-dojo -n panther exec deploy/nginx-immutable -- touch /usr/share/nginx/html/x
# touch: /usr/share/nginx/html/x: Read-only file system
```

If the Pod crashes, read its logs: nginx names the path it cannot write
(`mkdir() "/var/cache/nginx/client_temp" failed (30: Read-only file system)`).

**Explanation:** with a read-only root filesystem an attacker cannot change
binaries or configuration inside the running container or drop tools into it.
The few paths that must stay writable are `emptyDir` volumes, which live only
as long as the Pod.

---
