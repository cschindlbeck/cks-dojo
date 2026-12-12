# CKS Simulation 4 - Solutions

This document contains the solutions for all 10 questions in CKS Simulation 4.
All commands run from the repo root. In the exam shell, `k` is `kubectl` with
the `cks-dojo` context.

---

## Question 1 | kubeconfig Contexts and Client Certificates

**Solution:**

```bash
KC=./exam/course/1/kubeconfig
k config get-contexts --kubeconfig $KC -o name > ./exam/course/1/contexts

k config view --kubeconfig $KC --raw \
  -o jsonpath='{.users[?(@.name=="auditor")].user.client-certificate-data}' \
  | base64 -d > ./exam/course/1/auditor.crt
head -1 ./exam/course/1/auditor.crt
# -----BEGIN CERTIFICATE-----

openssl x509 -in ./exam/course/1/auditor.crt -noout -subject
# subject=O=audit-k3x9q2, CN=auditor
echo audit-k3x9q2 > ./exam/course/1/auditor-org
```

Use the organization that your certificate shows. Setup makes a new one each
time.

**Explanation:** Without `--raw`, `kubectl config view` hides all certificate
and key data. It prints `DATA+OMITTED` or `REDACTED`, and `base64 -d` makes an
empty or broken file from it. `--kubeconfig` reads only this file, so your
own kubeconfig stays unchanged. The filter `[?(@.name=="auditor")]` picks the
user by name. In the kubeconfig, the certificate is base64 of the PEM text,
so one `base64 -d` gives the PEM block.

---

## Question 2 | kube-bench on Both Nodes

**Solution:**

Control-plane node:

```bash
minikube ssh -p cks-dojo -n cks-dojo
sudo -i
ps -ef | grep -o -- '--data-dir=[^ ]*'
# --data-dir=/var/lib/minikube/etcd
useradd --system --user-group --shell /usr/sbin/nologin etcd
chown -R etcd:etcd /var/lib/minikube/etcd
chmod 600 /etc/kubernetes/admin.conf
exit
exit
```

Worker node:

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
chmod 600 /var/lib/kubelet/config.yaml
exit
exit
```

Run kube-bench only for the three checks:

```bash
sed 's/"master"\]/"master", "--check", "1.1.12,1.1.13"]/' \
  exams/cks-simulation4/templates/kube-bench-master.yaml > /tmp/kb-master.yaml
sed 's/"node"\]/"node", "--check", "4.1.9"]/' \
  exams/cks-simulation4/templates/kube-bench-node.yaml > /tmp/kb-node.yaml
k -n default delete job kube-bench-master kube-bench-node --ignore-not-found
k -n default apply -f /tmp/kb-master.yaml -f /tmp/kb-node.yaml
k -n default wait --for=condition=complete job/kube-bench-master job/kube-bench-node --timeout=180s
k -n default logs job/kube-bench-master > ./exam/course/2/master.txt
k -n default logs job/kube-bench-node > ./exam/course/2/node.txt
grep -E '^\[(PASS|FAIL)\]' ./exam/course/2/*.txt
# ./exam/course/2/master.txt:[PASS] 1.1.12 Ensure that the etcd data directory ownership is set to etcd:etcd (Automated)
# ./exam/course/2/master.txt:[PASS] 1.1.13 Ensure that the default administrative credential file permissions are set to 600 (Automated)
# ./exam/course/2/node.txt:[PASS] 4.1.9 If the kubelet config.yaml configuration file is being used validate permissions set to 600 or more restrictive (Automated)
```

**Explanation:** `minikube ssh` logs you in as the user `docker`. Most files
in `/etc/kubernetes` and `/var/lib` belong to root, so you get "Permission
denied" without `sudo -i`. Check the prompt: `root@...#` means root.

kube-bench output is long. Read it like this:

- `--check 1.1.12,1.1.13` runs only these checks. `--targets master` or
  `--targets node` picks the section.
- `grep -E '^\[FAIL\]'` lists the failed checks of a full run.
- The `== Remediations ... ==` block at the end has one paragraph per failed
  check, with the check ID first. `grep -A4 '^1.1.12 '` shows it.

The remediation says `chown etcd:etcd`, so the user and the group `etcd`
must exist. On this node, etcd runs as root, and root can still read the
directory. On a host with kube-bench installed, run
`kube-bench run --targets master --check 1.1.12` directly.

---

## Question 3 | Harden the Docker Daemon

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
cat > /etc/docker/daemon.json <<'EOF'
{
  "icc": false,
  "no-new-privileges": true
}
EOF
systemctl restart docker
systemctl is-active docker
# active
docker network inspect bridge --format '{{index .Options "com.docker.network.bridge.enable_icc"}}'
# false

docker run -d --name web --read-only --cap-drop ALL --user 1000 --memory 64m \
  --restart unless-stopped busybox:1.36 httpd -f -p 8080 -h /etc
docker run -d --name client --read-only --user 1000 busybox:1.36 sleep 86400

ip=$(docker inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' web)
docker exec web wget -qO- http://127.0.0.1:8080/hostname
# <container ID of web>
docker exec client wget -T 3 -qO- http://$ip:8080/hostname
# wget: download timed out
exit
exit
```

**Explanation:** `icc: false` blocks traffic between containers on the
default bridge `docker0`. A user-defined network needs its own option
`com.docker.network.bridge.enable_icc=false`. `no-new-privileges: true` is the
daemon default for `--security-opt no-new-privileges`. `docker info` shows it
under "Security Options".

If Docker does not start after the change, the JSON is wrong or a key is also
set as a flag in the systemd unit. `dockerd --validate --config-file
/etc/docker/daemon.json` checks the file, and `journalctl -u docker -n 20`
shows the error. After many restarts in a short time, systemd blocks the unit:
`systemctl reset-failed docker` clears this.

`--read-only` makes the root filesystem read-only. `--cap-drop ALL` drops all
capabilities. Port 8080 needs none, because it is above 1024.

---

## Question 4 | Secret Values without Surprises

**Solution:**

```bash
k -n mail-relay get secret smtp-auth -o jsonpath='{.data.password}' | base64 -d | od -c
# 0000000   R   e   l   a   y   -   P   a   s   s   -   4   7   1   1  \n
k -n mail-relay patch secret smtp-auth -p '{"stringData":{"password":"Relay-Pass-4711"}}'
k -n mail-relay get secret smtp-auth -o jsonpath='{.data.password}' | base64 -d | od -c
# 0000000   R   e   l   a   y   -   P   a   s   s   -   4   7   1   1

k -n mail-relay get secret partner-api -o jsonpath='{.data.api-key}' | base64 -d > ./exam/course/4/api-key
od -c ./exam/course/4/api-key

k -n mail-relay create secret generic relay-ca --from-file=ca.crt=./exam/course/4/relay-ca.crt
```

**Explanation:** `echo` adds a newline (`\n`) at the end, and base64 encodes
it too. These ways make no newline:

- `kubectl create secret generic --from-literal=key=value`
- `stringData` in YAML or in a patch. The API server encodes it.
- `echo -n value | base64` or `printf %s value | base64`

`od -c` or `cat -A` shows hidden characters: `\n` or a `$` at the end of the
line. `base64 -d > file` writes exactly the decoded bytes. `echo $(...)` would
add a newline again. `--from-file=key=path` takes every byte of the file,
also its last newline, and `key=` sets the key name. On Linux, `base64` wraps
long output after 76 characters. Use `base64 -w0` for a value on one line.

---

## Question 5 | Rotate an Immutable Secret

**Solution:**

Stop all Pods that use the Secret first:

```bash
k -n orders get deployment order-api
# READY 1/1: remember the replica count
k -n orders get pod order-sync -o yaml > /tmp/order-sync.yaml
k -n orders scale deployment order-api --replicas=0
k -n orders delete pod order-sync --grace-period=1
k -n orders get pods
# No resources found in orders namespace.
```

Create the Secret again, then start the Pods:

```bash
k -n orders delete secret db-con
k -n orders create secret generic db-con --from-literal=DB_PASSWORD='0rders-R0tated-2026' \
  --dry-run=client -o yaml > /tmp/db-con.yaml
echo 'immutable: true' >> /tmp/db-con.yaml
k apply -f /tmp/db-con.yaml

k create -f /tmp/order-sync.yaml
k -n orders scale deployment order-api --replicas=1
k -n orders rollout status deployment order-api
k -n orders exec order-sync -- printenv DB_PASSWORD
k -n orders exec deploy/order-api -- printenv DB_PASSWORD
# 0rders-R0tated-2026
```

**Explanation:** The data of an immutable Secret cannot change. Delete it and
create it again. `immutable` is a top-level field, next to `data`, not under
`metadata`.

A container reads environment variables only when it starts, so the Pods
must start again. The trap: the kubelet does not watch immutable Secrets. It
keeps its cached copy as long as at least one Pod on the node uses the
Secret. `kubectl rollout restart` starts the new Pod before it stops the old
one, so the new Pod gets the old value from the cache. Stop all Pods that use
the Secret, then start them again. Check the value with `printenv` in each
Pod.

A bare Pod has no controller. Save its YAML, delete it, and create it again.
`kubectl create -f` and `kubectl replace --force -f` accept the saved YAML.
`--grace-period=1` saves the 30 seconds that `sleep` as PID 1 would wait.
Mounted Secrets update by themselves after some time, but not for an
immutable Secret and not with `subPath`.

---

## Question 6 | ConfigMap to Secret

**Solution:**

```bash
mkdir -p /tmp/app-data
for f in db.conf api.token; do
  k -n reporting exec deploy/report-ui -- cat /app/config/$f > /tmp/app-data/$f
done
k -n reporting create secret generic app-data --from-file=/tmp/app-data
k -n reporting get secret app-data -o jsonpath='{.data}'

k -n reporting patch deployment report-ui --type=json -p '[
  {"op": "replace", "path": "/spec/template/spec/volumes/0",
   "value": {"name": "config", "secret": {"secretName": "app-data"}}},
  {"op": "add", "path": "/spec/template/spec/containers/0/volumeMounts/0/readOnly", "value": true}]'
k -n reporting rollout status deployment report-ui
k -n reporting delete configmap app-data
k -n reporting exec deploy/report-ui -- cat /app/config/api.token
```

With `k edit deployment report-ui`, the result is:

```yaml
          volumeMounts:
            - name: config
              mountPath: /app/config
              readOnly: true
      volumes:
        - name: config
          secret:
            secretName: app-data
```

**Explanation:** `--from-file=<directory>` makes one key per file, with the
file name as the key and the exact bytes as the value. The files from the
running Pod are the ConfigMap values. A Secret volume uses `secretName`, a
ConfigMap volume uses `name`. Delete the ConfigMap after the rollout, so that
the old Pod can run until the new one is ready.

---

## Question 7 | CiliumNetworkPolicy with a Deny Rule

**Solution:**

```yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: egress-guard
  namespace: edge
spec:
  endpointSelector: {}
  egressDeny:
    - toCIDR:
        - 169.254.169.254/32
      toPorts:
        - ports:
            - port: "80"
              protocol: TCP
  egress:
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: kube-system
            k8s:k8s-app: kube-dns
      toPorts:
        - ports:
            - port: "53"
              protocol: UDP
            - port: "53"
              protocol: TCP
    - toEndpoints:
        - {}
    - toEntities:
        - world
```

```bash
k apply -f egress-guard.yaml
k -n edge get ciliumnetworkpolicies
```

**Explanation:**

- `endpointSelector: {}` selects all Pods in the namespace of the policy.
- When a Pod has at least one egress allow rule, Cilium drops all other
  egress of this Pod. So you must allow DNS, the own namespace and the
  internet yourself.
- A deny rule wins over all allow rules, also over `toEntities: world`.
  With `toPorts`, it denies only this port. Without `toPorts`, it denies the
  whole IP.
- Labels of another namespace: `k8s:io.kubernetes.pod.namespace`. A selector
  without it matches only Pods in the namespace of the policy, so
  `toEndpoints: [{}]` means "all Pods in my namespace".
- `world` is everything outside the cluster. `toCIDR: [0.0.0.0/0]` works too.
- Ports are strings. `kubectl explain ciliumnetworkpolicy.spec.egressDeny`
  shows the fields. In Kubernetes 1.37, the short name `cnp` can also match
  `clusternetworkpolicies`, so use the full name.

---

## Question 8 | CiliumNetworkPolicy for Ingress

**Solution:**

```yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: db-ingress
  namespace: ledger
spec:
  endpointSelector:
    matchLabels:
      app: db
  ingress:
    - fromEndpoints:
        - matchLabels:
            app: api
            k8s:io.kubernetes.pod.namespace: ledger-api
      toPorts:
        - ports:
            - port: "5432"
              protocol: TCP
    - fromEntities:
        - host
  ingressDeny:
    - fromEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: legacy-zone
```

```bash
k apply -f db-ingress.yaml
```

**Explanation:** Labels in one `matchLabels` must all match (AND). Two list
items under `fromEndpoints` are alternatives (OR). Two items `app: api` and
`k8s:io.kubernetes.pod.namespace: ledger-api` would allow all Pods of
`ledger-api`, and `app: api` alone would select only Pods in `ledger`, the
namespace of the policy. The Pods of `batch` in `legacy-zone` also carry
`app=api`. The namespace label keeps them out, and the deny rule blocks them
even if another policy allows them. `host` is the local node, for example the
kubelet probes. Other entities: `world`, `cluster`, `remote-node`,
`kube-apiserver`, `all`.

---

## Question 9 | Falco Rules from Scratch

**Solution:**

`/tmp/falco-q9.yaml`:

```yaml
customRules:
  cks-rules.yaml: |-
    - rule: Key file read in container
      desc: A process in a container reads a file below /srv/keys/
      condition: open_read and container.id != host and fd.name startswith /srv/keys/
      output: "%evt.time,%container.id,%k8s.pod.name,%fd.name"
      priority: WARNING
    - rule: Signal sent in container
      desc: A process in a container sends a signal with the kill system call
      condition: evt.type = kill and container.id != host
      output: "%evt.time,%container.id,%k8s.pod.name,%proc.name"
      priority: NOTICE
```

```bash
helm -n falco get values falco
helm -n falco upgrade falco falcosecurity/falco --version 9.2.2 --reuse-values -f /tmp/falco-q9.yaml
k -n falco rollout status ds/falco

k -n falco-lab4 exec deploy/keystore -- cat /srv/keys/signing.key
k -n falco-lab4 exec deploy/keystore -- sh -c 'sleep 30 & kill $!'

k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 | grep ',keystore-'
# 09:12:01.482913377: Warning 09:12:01.482913377,4f2d8c1a9b3e,keystore-6c9d8f7b5-x2kqp,/srv/keys/signing.key container_id=...
# 09:12:05.119284731: Notice 09:12:05.119284731,4f2d8c1a9b3e,keystore-6c9d8f7b5-x2kqp,sh container_id=...
k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 | grep 'Warning .*,keystore-' | tail -n1 > ./exam/course/9/alerts.log
k -n falco logs -l app.kubernetes.io/name=falco -c falco --tail=-1 | grep 'Notice .*,keystore-' | tail -n1 >> ./exam/course/9/alerts.log
```

**Explanation:**

- A rule has `rule`, `desc`, `condition`, `output` and `priority`.
- In `output`, a field needs `%`: `%container.id` prints the ID,
  `container.id` prints the text "container.id".
- A YAML value cannot start with `%`, so put the output in quotes.
- `container.id != host` (or the macro `container`) limits a rule to
  containers.
- `open_read` is a macro of the default rules: an `open`, `openat` or
  `openat2` call that opens a file for reading.
- `evt.type = kill` matches the system call. `proc.name = kill` with
  `evt.type = execve` matches only the start of the program `/bin/kill`, so
  it misses the shell builtin. Then `proc.name` is the shell, here `sh`.
- Field names: `falco --list` in the Falco Pod, or falco.org/docs under
  "Supported Fields".
- `kubectl logs -l` shows only 10 lines per Pod without `--tail=-1`.

In this minikube cluster, both nodes share one kernel, so the Falco on the
other node can log the same event with `<NA>` for the Pod name. Pick the
lines with the Pod name.

---

## Question 10 | Audit Policy in the Right Order

**Solution:**

`./exam/course/10/policy.yaml`:

```yaml
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages:
  - RequestReceived
rules:
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets"]
  - level: RequestResponse
    namespaces: ["audit-lab4"]
  - level: None
```

```bash
minikube ssh -p cks-dojo -n cks-dojo -- sudo mkdir -p /etc/kubernetes/audit /var/log/kubernetes/audit
minikube cp -p cks-dojo ./exam/course/10/policy.yaml cks-dojo:/etc/kubernetes/audit/policy.yaml
minikube ssh -p cks-dojo -n cks-dojo
sudo -i
cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.bak
vim /etc/kubernetes/manifests/kube-apiserver.yaml
```

The flags, after `- kube-apiserver`. If exam 1 or exam 2 left audit flags,
change them, so that each flag is there once:

```yaml
    - --audit-policy-file=/etc/kubernetes/audit/policy.yaml
    - --audit-log-path=/var/log/kubernetes/audit/audit.log
    - --audit-log-maxbackup=1
    - --audit-log-maxsize=20
```

If they are not there yet, add to `volumeMounts`:

```yaml
    - mountPath: /etc/kubernetes/audit/policy.yaml
      name: audit-policy
      readOnly: true
    - mountPath: /var/log/kubernetes/audit/
      name: audit-log
```

And to `volumes`:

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

Wait for the restart, then empty the log:

```bash
watch crictl ps --name kube-apiserver
truncate -s 0 /var/log/kubernetes/audit/audit.log
tail -n1 /var/log/kubernetes/audit/audit.log
exit
exit
```

**Explanation:** The first rule that matches a request sets its level. The
colleague's policy starts with `- level: Metadata` without a filter. It
matches every request, so the rules after it never apply. Specific rules go
first, the catch-all goes last. Here, a Secret in `audit-lab4` matches rule
2 and rule 3. The order makes it `Metadata`, so no Secret data gets into the
log. `- level: None` at the end means "log nothing else". `omitStages` at the
top applies to all rules.

kube-apiserver reads the policy only at start. The kubelet restarts the
static Pod only when the manifest changes. If you changed only the policy
file, move the manifest out of `/etc/kubernetes/manifests/` and back. Empty
the log after the restart, else it still holds old entries. `truncate -s 0`
keeps the file that kube-apiserver writes to.
