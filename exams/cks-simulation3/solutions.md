# CKS Simulation 3 - Solutions

This document contains the solutions for all 20 questions in CKS Simulation 3.
All commands run from the repo root. In the exam shell, `k` is `kubectl` with
the `cks-dojo` context.

---

## Question 1 | Tenant Isolation with NetworkPolicies

**Solution:**

`./exam/course/1/netpol.yaml`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: tenant-isolation
  namespace: tenant-a
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
  ingress:
    - from:
        - podSelector: {}
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: observability
          podSelector:
            matchLabels:
              app: prometheus
      ports:
        - protocol: TCP
          port: 80
  egress:
    - to:
        - podSelector: {}
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

```bash
k apply -f ./exam/course/1/netpol.yaml
```

**Explanation:** `podSelector: {}` selects all Pods in `tenant-a`, and both
`policyTypes` turn on the default deny for ingress and egress. In the `from`
list, a `podSelector` alone means "Pods in the same namespace". The second
entry has `namespaceSelector` and `podSelector` in the same list item. That is
an AND: only Pods with `app=prometheus` in `observability`. If they were two
list items (two dashes), it would be an OR, and every Pod in `observability`
would get access. The egress rule for DNS is needed because the default deny
also blocks lookups of `api-svc`. The namespace has the automatic label
`kubernetes.io/metadata.name`, so no extra labels are needed.

---

## Question 2 | CIS Benchmark for Controller Manager and Scheduler

**Solution:**

```bash
k apply -f ./exams/cks-simulation3/templates/kube-bench-job.yaml
k wait --for=condition=complete job/kube-bench --timeout=120s
k logs job/kube-bench > ./exam/course/2/kube-bench.txt
k delete job kube-bench
grep -E '^\[FAIL\] 1\.(3\.2|4\.1)' ./exam/course/2/kube-bench.txt
```

The failed checks are 1.3.2 (controller manager) and 1.4.1 (scheduler): "Ensure
that the --profiling argument is set to false". Add `- --profiling=false` to
the `command` list of both static Pod manifests on the control-plane node:

```bash
minikube ssh -p cks-dojo -n cks-dojo
sudo sed -i 's/^\(\s*\)- kube-controller-manager$/&\n\1- --profiling=false/' /etc/kubernetes/manifests/kube-controller-manager.yaml
sudo sed -i 's/^\(\s*\)- kube-scheduler$/&\n\1- --profiling=false/' /etc/kubernetes/manifests/kube-scheduler.yaml
exit
k -n kube-system get pods -w
```

**Explanation:** The kubelet watches `/etc/kubernetes/manifests/` and restarts a
static Pod when its file changes, so no `kubectl` command is needed. The flag
goes into the `command` list as one item. kube-bench with `--targets master`
checks the sections 1.3 (Controller Manager) and 1.4 (Scheduler) next to the
kube-apiserver and etcd checks. The profiling endpoint exposes runtime
internals and adds attack surface, so the CIS Benchmark wants it off. Wait for
both Pods to be `Ready` before you continue.

---

## Question 3 | Access the API Server with curl

**Solution:**

```bash
k -n api-lab create token inventory --duration=1h > ./exam/course/3/token

k config view --raw --minify --flatten -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ./exam/course/3/ca.crt

SERVER=$(k config view --minify -o jsonpath='{.clusters[0].cluster.server}')
echo "curl -s --cacert ./exam/course/3/ca.crt -H \"Authorization: Bearer \$(cat ./exam/course/3/token)\" $SERVER/api/v1/namespaces/api-lab/pods" > ./exam/course/3/curl.sh
bash ./exam/course/3/curl.sh > ./exam/course/3/pods.json
```

**Explanation:** `kubectl create token` asks the TokenRequest API for a bound
token. `--duration=1h` sets `exp - iat` to 3600 seconds. `--flatten` turns a
CA file reference (`certificate-authority:`) into embedded data. The kubeconfig
holds the CA certificate and the server URL. With `--cacert`, `curl` checks the
server certificate against the cluster CA, so `-k` is not needed. The token
goes into the `Authorization: Bearer` header. The Role of `inventory` allows
`get` and `list` on Pods in `api-lab`, so the call returns a `PodList`.

---

## Question 4 | Bootstrap Token for Worker Nodes

**Solution:**

```bash
cat <<'YAML' | k apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: bootstrap-token-dojo42
  namespace: kube-system
type: bootstrap.kubernetes.io/token
stringData:
  token-id: dojo42
  token-secret: 8a5f1c3e9b7d2f40
  usage-bootstrap-authentication: "true"
  usage-bootstrap-signing: "false"
  auth-extra-groups: system:bootstrappers:cks-workers
  expiration: "EXPIRATION"
YAML
```

Replace `EXPIRATION` before you apply it, for example with
`$(date -u -d '+12 hours' +%Y-%m-%dT%H:%M:%SZ)` on Linux or
`$(date -u -v+12H +%Y-%m-%dT%H:%M:%SZ)` on macOS. Then bind the group:

```bash
k create clusterrolebinding cks-workers-node-bootstrapper \
  --clusterrole=system:node-bootstrapper --group=system:bootstrappers:cks-workers
```

The same token with `kubeadm` on the control-plane node (use this instead of
the Secret):

```bash
minikube ssh -p cks-dojo -n cks-dojo
sudo /var/lib/minikube/binaries/*/kubeadm token create dojo42.8a5f1c3e9b7d2f40 \
  --ttl 12h --usages authentication --groups system:bootstrappers:cks-workers \
  --kubeconfig /etc/kubernetes/admin.conf
exit
```

Check it:

```bash
k --token dojo42.8a5f1c3e9b7d2f40 auth whoami
k auth can-i create certificatesigningrequests --as system:bootstrap:dojo42 --as-group system:bootstrappers:cks-workers   # yes
k auth can-i list secrets -A --as system:bootstrap:dojo42 --as-group system:bootstrappers:cks-workers                     # no
```

**Explanation:** A bootstrap token is a Secret `bootstrap-token-<id>` in
`kube-system` with the type `bootstrap.kubernetes.io/token`. The API server
accepts it as the user `system:bootstrap:<id>`, in the groups `system:bootstrappers`
and the ones in `auth-extra-groups`, only while it has not expired. Set
`usage-bootstrap-signing` to off: signing is only for the `cluster-info`
discovery, and an authentication token should not have more uses. A short
`expiration` limits the damage when the token leaks. The ClusterRole
`system:node-bootstrapper` allows only CSR calls, so the group cannot read
Secrets. When you run `k --token`, kubectl may still send the client
certificate of your kubeconfig. Then `whoami` shows the admin, not the token
user. Use a kubeconfig with only the server and the CA, as scoring does.

---

## Question 5 | Scope ClusterRoles with RoleBindings

**Solution:**

```bash
k create rolebinding sre-view --clusterrole=view --group=sre -n sre-prod
k create rolebinding sre-view --clusterrole=view --group=sre -n sre-staging
k create rolebinding sre-staging-edit --clusterrole=edit --group=sre -n sre-staging
k create clusterrole node-reader --verb=get,list,watch --resource=nodes
k create clusterrolebinding sre-node-reader --clusterrole=node-reader --group=sre
k delete clusterrolebinding sre-edit
```

Check it:

```bash
k auth can-i create deployments -n sre-staging --as=alex --as-group=sre   # yes
k auth can-i create deployments -n sre-prod --as=alex --as-group=sre      # no
k auth can-i create deployments -n default --as=alex --as-group=sre       # no
k auth can-i list pods -n sre-prod --as=alex --as-group=sre               # yes
k auth can-i watch nodes --as=alex --as-group=sre                         # yes
k auth can-i delete nodes --as=alex --as-group=sre                        # no
```

**Explanation:** A RoleBinding to a ClusterRole gives the rules of the
ClusterRole only in the namespace of the RoleBinding. So one reusable
ClusterRole (`view`, `edit`) can be scoped per namespace. Nodes are not
namespaced, so reading them needs a ClusterRoleBinding. Add the new bindings
before you delete `sre-edit`, so the team keeps access during the change.
Rights only add up, so the ClusterRoleBinding `sre-edit` must go, or the
group could still edit everywhere.

---

## Question 6 | Remove Impersonation and Wildcards

**Solution:**

```bash
k edit clusterrole platform-ops
```

```yaml
rules:
  - apiGroups: ["apps"]
    resources: ["deployments", "statefulsets", "daemonsets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods", "pods/log"]
    verbs: ["get", "list", "watch"]
```

Check it:

```bash
SA=system:serviceaccount:platform:ops-bot
k auth can-i impersonate users --as $SA                          # no
k auth can-i impersonate serviceaccounts --as $SA                # no
k auth can-i create clusterrolebindings --as $SA                 # no
k auth can-i patch deployments.apps -n platform --as $SA         # yes
k auth can-i get pods --subresource=log -n platform --as $SA     # yes
```

**Explanation:** `impersonate` lets a subject act as any user, group or
ServiceAccount in its scope, including `system:masters`, so it is a full
cluster takeover. Write access to ClusterRoleBindings allows the same: the
subject can bind `cluster-admin` to itself. The `*` on `apps` also covers
resources you did not name, and new ones in later versions. List the
resources and verbs instead (least privilege). The rule for `pods` stays as it
was. Change the ClusterRole only: the binding already points to the right
subject.

---

## Question 7 | SSH Hardening

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
```

```bash
grep -n Include /etc/ssh/sshd_config
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|permitemptypasswords|maxauthtries) '
sudo grep -rn -iE 'PermitRootLogin|PasswordAuthentication|PermitEmptyPasswords|MaxAuthTries' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/
sudo vi /etc/ssh/sshd_config.d/10-legacy.conf
```

```
PermitRootLogin no
PasswordAuthentication no
PermitEmptyPasswords no
MaxAuthTries 3
```

```bash
sudo sed -i '/backdoor@/d' /root/.ssh/authorized_keys
sudo sshd -t && sudo systemctl reload ssh
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|permitemptypasswords|maxauthtries) '
exit
```

Test from a second terminal: `minikube ssh -p cks-dojo -n cks-dojo-m02 -- true`.

**Explanation:** sshd reads the `Include` line first and uses the first value
of each keyword. So `10-legacy.conf` wins over `/etc/ssh/sshd_config`: a
`PermitRootLogin no` in the main file has no effect while the drop-in says
`yes`. Change the drop-in. `sshd -t` checks the syntax, so a typo cannot stop
sshd on reload. Keep `PubkeyAuthentication` on: `minikube ssh` logs in as
the user `docker` with a key. `PasswordAuthentication no` does not affect
it. Root login is off, but key login of other users stays. The reload keeps
open sessions.

---

## Question 8 | Write a seccomp Profile

**Solution:**

```bash
mkdir -p exam/course/8
cat > exam/course/8/no-unshare.json <<'JSON'
{
  "defaultAction": "SCMP_ACT_ALLOW",
  "syscalls": [
    {
      "names": ["unshare", "setns"],
      "action": "SCMP_ACT_ERRNO"
    }
  ]
}
JSON

for n in cks-dojo cks-dojo-m02; do
  minikube cp -p cks-dojo exam/course/8/no-unshare.json $n:/var/lib/kubelet/seccomp/profiles/no-unshare.json
done

k -n seccomp-lab edit deployment sandbox-tool
```

```yaml
      securityContext:
        seccompProfile:
          type: Localhost
          localhostProfile: profiles/no-unshare.json
```

Check it:

```bash
k -n seccomp-lab rollout status deployment sandbox-tool
k -n seccomp-lab exec deploy/sandbox-tool -- unshare -U true   # Operation not permitted
k -n seccomp-lab exec deploy/sandbox-tool -- touch /tmp/x      # works
```

**Explanation:** A `Localhost` profile is a path below the kubelet seccomp
directory (`/var/lib/kubelet/seccomp`) of the node that runs the Pod. So the
file must exist on every node where the Pod can run. If it is missing, the Pod
stays in `CreateContainerError`. The profile allows everything except
`unshare` and `setns`, so the tool still works but cannot create new
namespaces. `SCMP_ACT_ERRNO` returns an error to the process. A Pod
template change starts a new Pod, because a seccomp profile cannot change in a
running container.

---

## Question 9 | Limit Resources with ResourceQuota and LimitRange

**Solution:**

```bash
k -n tenant-quota apply -f - <<'YAML'
apiVersion: v1
kind: ResourceQuota
metadata:
  name: tenant-quota
spec:
  hard:
    pods: "10"
    requests.cpu: "2"
    requests.memory: 2Gi
    limits.cpu: "4"
    limits.memory: 4Gi
    services.nodeports: "0"
---
apiVersion: v1
kind: LimitRange
metadata:
  name: tenant-defaults
spec:
  limits:
    - type: Container
      default:
        cpu: 500m
        memory: 256Mi
      defaultRequest:
        cpu: 100m
        memory: 128Mi
      max:
        cpu: "1"
        memory: 1Gi
YAML

k -n tenant-quota rollout restart deployment worker
k -n tenant-quota rollout status deployment worker
```

Check it:

```bash
k -n tenant-quota describe resourcequota tenant-quota
k -n tenant-quota get pod -l app=worker -o jsonpath='{.items[0].spec.containers[0].resources}'
k -n tenant-quota create service nodeport np --tcp=80:80   # forbidden
```

**Explanation:** A ResourceQuota that limits `requests` and `limits` makes
every new Pod declare them, or the API server rejects it. The LimitRange fills
in the defaults for containers without resources, so `worker` can still start.
The LimitRange only changes new Pods, so the existing `worker` Pods keep
running without resources until `rollout restart` replaces them. The `max` of
the LimitRange rejects a Pod that asks for 2 CPU. `services.nodeports: "0"`
rejects NodePort Services. With 3 replicas at 100m and 128Mi, `worker` fits
the quota.

---

## Question 10 | Move Credentials out of a ConfigMap

**Solution:**

```bash
k -n config-lab create secret generic billing-db --from-literal=password='Bl11ing-Db-2026!'
k -n config-lab patch configmap app-config --type=json -p '[{"op":"remove","path":"/data/DB_PASSWORD"}]'
k -n config-lab edit deployment billing
```

```yaml
    spec:
      containers:
        - name: billing
          volumeMounts:
            - name: db
              mountPath: /etc/billing/db
              readOnly: true
      volumes:
        - name: db
          secret:
            secretName: billing-db
            defaultMode: 0400
```

Check it:

```bash
k -n config-lab rollout status deployment billing
k -n config-lab exec deploy/billing -- cat /etc/billing/db/password
k -n config-lab exec deploy/billing -- stat -L -c %a /etc/billing/db/password
k -n config-lab exec deploy/billing -- env | grep -E 'LOG_LEVEL|DB_'
```

**Explanation:** The `envFrom` stays: it still loads `LOG_LEVEL` and `DB_HOST`.
The password is gone from the ConfigMap, so it is gone from the environment
after the Pod restarts. Environment variables show up in `kubectl describe`,
in `/proc/<pid>/environ` and in crash dumps. A mounted Secret file can have a
restrictive mode. `defaultMode: 0400` in YAML is the octal number 256 in the
API. The file in the mount is a symlink into a hidden directory, so check it
with `stat -L`. The Pod template change starts a new Pod. Without it, the old
Pod would keep `DB_PASSWORD` in its environment.

---

## Question 11 | Pod-to-Pod Encryption with WireGuard

**Solution:**

```bash
k patch felixconfiguration.crd.projectcalico.org default --type=merge -p '{"spec":{"wireguardEnabled":true}}'

# wait until both nodes have the key
k get nodes -o custom-columns='NAME:.metadata.name,KEY:.metadata.annotations.projectcalico\.org/WireguardPublicKey'

mkdir -p exam/course/11
k get node cks-dojo-m02 -o jsonpath='{.metadata.annotations.projectcalico\.org/WireguardPublicKey}' > exam/course/11/m02-pubkey.txt
```

Check it:

```bash
minikube ssh -p cks-dojo -n cks-dojo -- ip link show wireguard.cali
minikube ssh -p cks-dojo -n cks-dojo -- sudo wg show
k -n crypto-lab exec deploy/client -- wget -q -O- http://server-svc | head -3
minikube ssh -p cks-dojo -n cks-dojo -- cat /sys/class/net/wireguard.cali/statistics/tx_bytes
```

**Explanation:** Calico (Felix) reads `wireguardEnabled` from the
FelixConfiguration `default`. It creates the interface `wireguard.cali` on each
node, generates a key pair, and publishes the public key in a node annotation.
Then Calico routes the traffic between Pods on different nodes through
WireGuard, so it is encrypted and authenticated between the nodes. Traffic
between Pods on the same node stays local. The `tx_bytes` counter of
`wireguard.cali` grows when the node sends Pod traffic: this shows that the
traffic really uses the tunnel and not the plain node network.

---

## Question 12 | Shared Volume with fsGroup

**Solution:**

```bash
k -n share-lab edit deployment report-gen
```

```yaml
    spec:
      securityContext:
        runAsUser: 2000
        runAsGroup: 3000
        fsGroup: 4000
        runAsNonRoot: true
      containers:
        - name: writer
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
            readOnlyRootFilesystem: true
        - name: reader
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
            readOnlyRootFilesystem: true
```

Keep the existing `command`, `volumeMounts` and `volumes` of both containers.
Then:

```bash
k -n share-lab rollout status deployment report-gen
mkdir -p exam/course/12
k -n share-lab exec deploy/report-gen -c writer -- id > exam/course/12/id.txt
k -n share-lab exec deploy/report-gen -c writer -- ls -ln /data
```

**Explanation:** `runAsUser`, `runAsGroup` and `runAsNonRoot` set the process
identity. `fsGroup: 4000` makes the kubelet give the `emptyDir` to group 4000
with the setgid bit, and adds 4000 to the supplementary groups of every
container. New files in the volume get group 4000, so `writer` and `reader`
can share them even with different primary groups. The root filesystem is
read-only, but `/data` is a separate mounted volume and stays writable.
Dropping `ALL` capabilities and disabling privilege escalation removes the
other ways to gain rights.

---

## Question 13 | Scan a Pod Manifest with kubesec

**Solution:**

```bash
kubesec scan exam/course/13/pod.yaml
```

The scan reports `Privileged` and `HostPID` as critical. Change the Pod in
`./exam/course/13/pod.yaml`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: kubesec-demo
  namespace: kubesec-lab
  labels:
    app: kubesec-demo
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 20000
    runAsGroup: 20000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: app
      image: busybox:1.36
      command: ["sleep", "3600"]
      resources:
        requests:
          cpu: 50m
          memory: 32Mi
        limits:
          cpu: 100m
          memory: 64Mi
      securityContext:
        privileged: false
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        runAsNonRoot: true
        runAsUser: 20000
        capabilities:
          drop: ["ALL"]
```

```bash
kubesec scan exam/course/13/pod.yaml > exam/course/13/kubesec.json
jq '.[0] | {object, valid, score, critical: .scoring.critical}' exam/course/13/kubesec.json
k apply -f exam/course/13/pod.yaml
k -n kubesec-lab get pod kubesec-demo
```

The score of this manifest is 11 with kubesec (v2 from `go install`) and
there are no critical entries.

**Explanation:** kubesec scores a manifest statically. Critical findings
subtract many points: `privileged: true` (-30) and `hostPID: true` (-9). Good
settings add points: a read-only root filesystem, `runAsNonRoot`, a UID above
10000, dropped capabilities, resource limits and requests, a seccomp profile,
and `allowPrivilegeEscalation: false`. A UID above 10000 avoids a clash with
UIDs of the host. The remaining advice (AppArmor, service account) is optional.

---

## Question 14 | Lint a Deployment with KubeLinter

**Solution:**

```bash
kube-linter lint exam/course/14/deployment.yaml
```

With kube-linter 0.8.3 the seed triggers these default checks: `latest-tag`,
`no-read-only-root-fs`, `privilege-escalation-container`, `run-as-non-root`,
`unset-cpu-requirements` and `unset-memory-requirements`. Change
`./exam/course/14/deployment.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: lint-demo
  namespace: lint-lab
  labels:
    app: lint-demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: lint-demo
  template:
    metadata:
      labels:
        app: lint-demo
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 101
      containers:
        - name: web
          image: nginx:1.25-alpine
          ports:
            - containerPort: 80
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 100m
              memory: 128Mi
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          volumeMounts:
            - name: cache
              mountPath: /var/cache/nginx
            - name: run
              mountPath: /var/run
            - name: tmp
              mountPath: /tmp
      volumes:
        - name: cache
          emptyDir: {}
        - name: run
          emptyDir: {}
        - name: tmp
          emptyDir: {}
```

```bash
kube-linter lint exam/course/14/deployment.yaml | tee exam/course/14/lint.txt
k apply -f exam/course/14/deployment.yaml
k -n lint-lab rollout status deployment lint-demo
```

**Explanation:** KubeLinter checks manifests against built-in checks before
anything runs. `latest-tag` rejects an image without a fixed tag, because the
content of `latest` can change. The other checks ask for a read-only root
filesystem, a non-root user, no privilege escalation, and CPU and memory
settings. nginx runs as UID 101 (the user `nginx` in the image). It writes to
`/var/cache/nginx` and `/var/run`, so these paths need `emptyDir` volumes when
the root filesystem is read-only. `/tmp` is mounted too, for temporary files.

---

## Question 15 | Minimize the Base Image

**Solution:**

`./exam/course/15/Dockerfile`:

```dockerfile
FROM alpine:3.20
COPY app.sh /usr/local/bin/app.sh
RUN chmod +x /usr/local/bin/app.sh
USER 10001
CMD ["/usr/local/bin/app.sh"]
```

```bash
minikube -p cks-dojo image build --all -t cks/report:1.0 exam/course/15
minikube -p cks-dojo ssh -n cks-dojo -- sudo crictl images | grep report
```

`./exam/course/15/report.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: report
  namespace: image-lab
spec:
  replicas: 1
  selector:
    matchLabels:
      app: report
  template:
    metadata:
      labels:
        app: report
    spec:
      containers:
        - name: report
          image: cks/report:1.0
          imagePullPolicy: Never
```

```bash
k apply -f exam/course/15/report.yaml
k -n image-lab rollout status deployment report
k -n image-lab exec deploy/report -- id -u
```

The image has about 4 MB. The limit is 10 MB.

**Explanation:** a smaller base image has fewer packages and so fewer
vulnerabilities and a smaller attack surface. `alpine` has no package
installation step here, and the app only needs `sh`. `USER 10001` makes the
container run as a non-root user. `minikube image build` builds inside the
node runtime. The flag `--all` builds on both nodes, so the Pod can start on
either node. `imagePullPolicy: Never` tells the kubelet to use the local image
and not to pull it, because the image is in no registry.

---

## Question 16 | Find Leaked Secrets with Trivy

**Solution:**

```bash
cd exam/course/16
trivy fs --scanners secret --format json -o secrets.json app
jq -r '.Results[] | select(.Secrets) | .Target' secrets.json
```

The targets are relative to `app/`. Write them with the `app/` prefix, sorted,
to `./exam/course/16/files.txt`:

```bash
jq -r '.Results[] | select(.Secrets) | "app/" + .Target' secrets.json | sort > files.txt
cat files.txt
```

The file holds `app/certs/dev.key`, `app/config/settings.py` and
`app/scripts/deploy.sh`.

Remove the secrets:

```bash
rm app/certs/dev.key
sed -i.bak -E '/AWS_ACCESS_KEY_ID|AWS_SECRET_ACCESS_KEY/d' app/config/settings.py
sed -i.bak '/GITHUB_TOKEN/d' app/scripts/deploy.sh
rm app/config/*.bak app/scripts/*.bak
trivy fs --scanners secret app
```

The last scan reports no secrets.

**Explanation:** `trivy fs --scanners secret` matches files against built-in
rules for key formats: here a private key, an AWS access key ID and secret
key, and a GitHub personal access token. A leaked secret stays valid until
someone revokes it. Remove it from the files, and also revoke and rotate it,
because the value is still in the Git history. A secret is better read at
runtime from a Secret or a secret manager. The checksum of the clean files
shows that the fix only changed the files with secrets.

---

## Question 17 | Override a Falco Default Rule

**Solution:**

`falco-q17.yaml`:

```yaml
falco:
  json_output: true
customRules:
  override-shell.yaml: |-
    - rule: Terminal shell in container
      priority: ERROR
      output: "Shell in container: user=%user.name pod=%k8s.pod.name ns=%k8s.ns.name cmd=%proc.cmdline"
      override:
        priority: replace
        output: replace
```

```bash
helm -n falco upgrade falco falcosecurity/falco --version 9.2.2 --reuse-values -f falco-q17.yaml
k -n falco rollout status ds/falco

k -n falco-lab3 exec -it deploy/toolbox -- sh
# / # exit

k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 \
  | grep '"rule":"Terminal shell in container"' | grep 'ns=falco-lab3' | tail -n1 > ./exam/course/17/alert.json
jq . ./exam/course/17/alert.json
# {
#   "hostname": "cks-dojo",
#   "output": "08:29:58.466895105: Error Shell in container: user=root pod=toolbox-... ns=falco-lab3 cmd=sh ...",
#   "priority": "Error",
#   "rule": "Terminal shell in container",
#   ...
# }
```

**Explanation:** A rule with the same name and an `override` block changes
only the listed keys of the default rule. `replace` sets a new value, `append`
adds to the old one. The chart writes `customRules` into the ConfigMap
`falco-rules`, and Falco loads it from `/etc/falco/rules.d` after
`falco_rules.yaml`. falcoctl can update `falco_rules.yaml`, and the override in
its own file survives this update. The output
needs quotes in YAML because it holds `: `. Falco appends container fields
(`container_id=...`) to the output. In this minikube cluster, both nodes share
one kernel, so the Falco on the other node can log the same shell with
`<NA>` fields. Pick the line with `ns=falco-lab3`.

---

## Question 18 | Find Mutable Pods

**Solution:**

```bash
k -n immutable-audit get pods -o json | jq -r '.items[]
  | select(any(.spec.containers[];
      .securityContext.readOnlyRootFilesystem != true or .securityContext.privileged == true))
  | .metadata.name' | sort > ./exam/course/18/mutable.txt
cat ./exam/course/18/mutable.txt
# legacy
# metrics
# queue
# sidecar-pod

k -n immutable-audit delete pod $(cat ./exam/course/18/mutable.txt)
k -n immutable-audit get pods
# frontend and cache are Running
```

**Explanation:** `metrics` has a read-only root file system, but it is
privileged: it can remount file systems and write to the host. `queue` sets
`readOnlyRootFilesystem: false`, `legacy` has no securityContext, and one of
the two containers of `sidecar-pod` has a writable root file system. One
mutable container makes the whole Pod mutable. Check `initContainers` too when
a Pod has them.

---

## Question 19 | Audit Log Forensics

**Solution:**

```bash
cd exam/course/19
jq -r 'select(.user.username == "system:serviceaccount:payments:reporter") | .sourceIPs[0]' audit.log | sort | uniq -c
#   18 10.244.214.9
#   13 203.0.113.77
echo 203.0.113.77 > ip.txt

jq -r 'select(.sourceIPs[0] == "203.0.113.77" and .objectRef.resource == "secrets"
  and .verb == "get" and .responseStatus.code == 200) | .objectRef.name' audit.log | sort -u > secrets.txt
cat secrets.txt
# db-password
# stripe-api-key
# webhook-hmac

jq -s '[.[] | select(.sourceIPs[0] == "203.0.113.77" and .responseStatus.code == 403)] | length' audit.log > forbidden.txt
cat forbidden.txt
# 10
cd -

k -n payments get rolebindings -o wide
k -n payments delete rolebinding reporter-secrets
k -n payments get sa reporter -o jsonpath='{.metadata.uid}{"\n"}'
k -n payments delete sa reporter
k -n payments create sa reporter
k -n payments get sa reporter -o jsonpath='{.metadata.uid}{"\n"}'
k auth can-i get secrets -n payments --as=system:serviceaccount:payments:reporter
# no
```

**Explanation:** `10.244.214.9` is a Pod IP: the normal job of `reporter`
inside the cluster. `203.0.113.77` is outside. From there, nine `list secrets`
calls (one of them cluster-wide on `/api/v1/secrets`, the others in single
namespaces) and one `get` of `admin-token` in `kube-system` got
`403`, and three `get` calls in `payments` got `200`. `ops-lead` and the
kubelet also read Secrets, but from inside. Tokens from the TokenRequest API
are bound to the UID of the ServiceAccount. A new ServiceAccount with the same
name gets a new UID, so the API server rejects all old tokens. After a leak,
also rotate the Secrets that were read.

---

## Question 20 | Container Forensics with crictl

**Solution:**

```bash
k -n forensics-lab get pods -o wide
minikube -p cks-dojo ssh -n cks-dojo-m02
```

On the node (repeat on the other node if `ps` finds nothing):

```bash
ps -eo pid,comm,args | grep 6667
# 99264 kworker-upd  nc 10.66.6.6 6667
pid=99264
cat /proc/$pid/comm
sudo readlink /proc/$pid/exe
# /tmp/.cache/kworker-upd
sudo sha256sum /proc/$pid/exe
# ad176a8d...  /proc/99264/exe
cat /proc/$pid/cgroup
# 0::/kubepods/besteffort/pod83cd.../4bb6f54b39cc...
sudo crictl ps --id 4bb6f54b39cc
# ... cache   ...   cache-76c79d5f7c-df2vd   forensics-lab
exit
```

```bash
echo cache > ./exam/course/20/deployment.txt
echo /tmp/.cache/kworker-upd > ./exam/course/20/path.txt
echo ad176a8d03f0003a9958f3c04c7187135de7f8181d089adfbeb21d17c1d033be > ./exam/course/20/sha256.txt
k -n forensics-lab delete deployment cache
k -n forensics-lab get deploy
```

Use the hash that `sha256sum` printed on your node. It depends on the CPU
architecture of the node.

**Explanation:** `comm` is the name of the executable file, here
`kworker-upd`, so `ps` shows a name like a kernel thread. A real kernel thread
has no executable: `/proc/<pid>/exe` is empty and `ps` shows the name in
brackets. The process is a copy of busybox started with `exec -a nc`: busybox
picks the applet from `argv[0]`, so the command line shows `nc`.
`/proc/<pid>/exe` links to the file that the process runs, with the path in
the container. `sha256sum /proc/<pid>/exe` also works when the file was
deleted. The cgroup path holds the container ID, and `crictl ps --id` or
`crictl inspect` shows its Pod.

---
