# CKS Simulation 4 - Solutions

This document contains the solutions for all 17 questions in CKS Simulation 4.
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

---

## Question 11 | Falco on the Node

**Solution:**

Find out how Falco runs on the node:

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
systemctl list-units --all | grep -i falco   # no unit
ps aux | grep -i '[f]alco'                    # only the Falco Pods of Question 9, if any
which falco                                   # /usr/bin/falco
ls /etc/falco/                                # falco.yaml, falco_rules.yaml, falco_rules.local.yaml, ...
grep -n -A 20 '^- rule: Read sensitive file untrusted' /etc/falco/falco_rules.yaml | grep -m1 -A 4 'output:'
```

Change the output with an override in the local rules file:

```bash
cat >> /etc/falco/falco_rules.local.yaml <<'RULE'
- rule: Read sensitive file untrusted
  output: "%evt.time,%k8s.ns.name,%k8s.pod.name,%user.name,%fd.name"
  override:
    output: replace
RULE

timeout 40 falco -U | grep --line-buffered ',shipyard,' | tee /tmp/falco.log
# 2026-12-14T06:28:07.488852213+0000: Warning 06:28:07.488852213,shipyard,dock-7c9f8d6b5-x2kqp,root,/etc/shadow container_id=...
# 2026-12-14T06:28:09.102938471+0000: Warning 06:28:09.102938471,shipyard,tug-5b8d7c6f9-q7w2e,root,/etc/shadow container_id=...
exit
exit
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat /tmp/falco.log > ./exam/course/11/falco.log
k -n shipyard scale deploy dock tug --replicas 0
```

**Explanation:**

- Falco can run in three ways: as a systemd unit, as a DaemonSet, or as a
  plain binary. Check all three. The packages name the unit
  `falco-modern-bpf`, `falco-kmod` or `falco-bpf`, not `falco`, so
  `systemctl status falco` finds nothing even when a unit exists.
  `systemctl list-units --all | grep -i falco` finds every unit.
- Here Falco is only a binary. It reads `/etc/falco/falco.yaml`, and that
  file loads `falco_rules.yaml`, then `falco_rules.local.yaml`, then
  `rules.d/`. Do not edit `falco_rules.yaml`: an update replaces it. A rule
  with the same name and `override: output: replace` in the local file
  changes only the output.
- `-U` writes each alert at once. Without it, `grep` and `tee` can get the
  lines late. `timeout 40` stops Falco after 40 seconds.
- Both nodes share one kernel, so this Falco also sees Pods of other
  namespaces, for example `runtime-lab` of exam 1. `grep ',shipyard,'` keeps
  only the alerts of this question.
- Save the log before you scale down. Without the Pods, there are no alerts.

---

## Question 12 | NetworkPolicy Egress that Must Work

**Solution:**

First look at the target side:

```bash
k -n atrium-core get netpol
k -n atrium-core get netpol -o yaml
# core-health: all Pods in atrium may connect on 2000
# core-api:    Pods with core-client=api in atrium may connect on 3000
# core-stream: Pods with core-client=stream in atrium may connect on 4000 and 5000
```

Give the Pods the labels that these policies allow:

```bash
k -n atrium patch deploy front-v1 -p '{"spec":{"template":{"metadata":{"labels":{"core-client":"api"}}}}}'
k -n atrium patch deploy front-v2 -p '{"spec":{"template":{"metadata":{"labels":{"core-client":"stream"}}}}}'
```

`/tmp/q12.yaml`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: front-v1-egress
  namespace: atrium
spec:
  podSelector:
    matchLabels:
      app: front-v1
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: atrium-core
          podSelector:
            matchLabels:
              app: core
      ports:
        - protocol: TCP
          port: 3000
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: front-v2-egress
  namespace: atrium
spec:
  podSelector:
    matchLabels:
      app: front-v2
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: atrium-core
          podSelector:
            matchLabels:
              app: core
      ports:
        - protocol: TCP
          port: 4000
        - protocol: TCP
          port: 5000
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

```bash
k apply -f /tmp/q12.yaml
k -n atrium rollout status deploy/front-v1
k -n atrium rollout status deploy/front-v2
k -n atrium exec deploy/front-v1 -- wget -T 2 -qO- http://core.atrium-core:3000   # core
k -n atrium exec deploy/front-v1 -- wget -T 2 -qO- http://core.atrium-core:2000   # download timed out
k -n atrium exec deploy/front-v1 -- wget -T 2 -qO- http://ext.atrium-ext:3000     # download timed out
k -n atrium exec deploy/front-v2 -- wget -T 2 -qO- http://core.atrium-core:5000   # core
```

**Explanation:**

- A connection needs two allows: egress on the source and ingress on the
  target. Your egress policy alone is not enough when the target namespace
  has ingress policies. Always run `k get netpol -A` first.
- The ingress policies in `atrium-core` allow ports 3000 to 5000 only for
  Pods with the label `core-client`. Without the label, the connection fails
  even with a correct egress policy.
- The Pods call `core` by name, so they need DNS. Without the DNS rule, the
  name lookup fails and every connection fails.
- Two items under `to` are OR. `- podSelector: {}` as its own item allows
  every Pod in the own namespace. `namespaceSelector` and `podSelector` in
  one item (one dash) are AND.
- `port` is the port of the Pod after the Service, not the Service port.
  Here both are the same.
- A `podSelector` with the label `app` affects only these Pods. `admin-tool`
  keeps all its egress.

---

## Question 13 | Verify Downloaded Binaries

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo
sudo -i
cd /opt/cks/downloads
cat > /tmp/release.sha512 <<'SUMS'
c5e47796824ca300774c61da1db8e88f35acbe87bbc3c6aa63041417761441ea172a5547e81c0ac5785b31ede9353902c0f2a0ac843b1583322fd992c14eba0f  kube-apiserver
9f0c44670deab923d455c5fd113f7e3a0f3ab10802c1430838f023228046815dc71d0ca3f41b00e18b319ac50eb7f9dcb802fed5bc29c44a06e22581e2acf41c  kube-controller-manager
b5bc500f4707ff4dc0e36cf0aab000642bd782053be5cd6a115eec75025d61a3f330cfd03d151ae580c9e1afc6685f57cb8e72a76a9bed8693dcb1445e0f6f18  kube-proxy
1501ea1546b70a5fde34020de69d15afea82c6b40c7b7f82f46cdf332d3d2eceaaf17bdb7914cace463506917855d1af52fe626b0afd58d413b8a043f1cbdcdf  kube-scheduler
f6c7ff1d66bab4bb8df027a4702e87536371c7174f582a7d25b263c9b60f6f35aa3f6167c243e3069745ae3441e2938ac04ed12729023d46ae70a4aea5f9785e  kubelet
SUMS
sha512sum -c /tmp/release.sha512
# kube-apiserver: OK
# kube-controller-manager: FAILED
# kube-proxy: FAILED
# kube-scheduler: OK
# kubelet: OK
rm kube-controller-manager kube-proxy
```

For one file: `echo "<checksum>  kubelet" | sha512sum -c`.

**Explanation:** The checksum of `kube-controller-manager` differs in
character 66, and the checksum of `kube-proxy` in character 119. The first
and the last characters are the same. Never compare checksums by eye. Let
`sha512sum -c` compare them. The format is the checksum, two spaces, and the
file name.

---

## Question 14 | Decode CertificateSigningRequests

**Solution:**

```bash
k get csr legacy-agent -o jsonpath='{.spec.request}' | base64 -d | openssl req -noout -subject
# subject=O=ops-k3x9, CN=agent-q2w8e4
echo agent-q2w8e4 > ./exam/course/14/legacy-agent-user
echo ops-k3x9 > ./exam/course/14/legacy-agent-group

openssl req -in ./exam/course/14/request.csr -noout -subject
# subject=O=ci, CN=ci-runner-a1b2c3
REQ=$(base64 < ./exam/course/14/request.csr | tr -d '\n')
sed -i.bak -e "s|{{NAME}}|ci-runner-a1b2c3|" -e "s|{{REQUEST}}|$REQ|" ./exam/course/14/csr.yaml
rm ./exam/course/14/csr.yaml.bak
grep -n '{{' ./exam/course/14/csr.yaml   # no output: no placeholder is left
k create -f ./exam/course/14/csr.yaml
k get csr ci-runner-a1b2c3
# NAME               AGE   SIGNERNAME                            REQUESTOR       CONDITION
# ci-runner-a1b2c3   2s    kubernetes.io/kube-apiserver-client   minikube-user   Pending
```

Use the names that your files show. Setup makes new ones each time.

**Explanation:**

- `openssl req` reads a CSR, `openssl x509` reads a certificate. The other
  flags are the same: `-in <file> -noout -subject` or `-noout -text`.
- `spec.request` of a CertificateSigningRequest is base64 of the PEM text.
  `base64 -d` gives the PEM, and `openssl req` reads it from stdin.
- `base64` breaks long lines on Linux. `tr -d '\n'` (or `base64 -w0` on
  Linux) makes one line.
- `sed` uses `|` as the separator here, because base64 text can hold `/`.
- After you fill in a template, search it for placeholders. One `{{NAME}}`
  that is left costs the point.

---

## Question 15 | Read a Secret from etcd

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo
sudo -i
grep etcd /etc/kubernetes/manifests/kube-apiserver.yaml
#    - --etcd-cafile=/var/lib/minikube/certs/etcd/ca.crt
#    - --etcd-certfile=/var/lib/minikube/certs/apiserver-etcd-client.crt
#    - --etcd-keyfile=/var/lib/minikube/certs/apiserver-etcd-client.key
#    - --etcd-servers=https://127.0.0.1:2379
E="etcdctl --endpoints https://127.0.0.1:2379 --cacert /var/lib/minikube/certs/etcd/ca.crt --cert /var/lib/minikube/certs/apiserver-etcd-client.crt --key /var/lib/minikube/certs/apiserver-etcd-client.key"
$E get /registry/secrets/etcd-lab4 --prefix --keys-only | grep . > /tmp/keys
cat /tmp/keys
# /registry/secrets/etcd-lab4/api-token
# /registry/secrets/etcd-lab4/db-root
# /registry/secrets/etcd-lab4/smtp-relay
$E get /registry/secrets/etcd-lab4/db-root > /tmp/etcd-secret
cat -v /tmp/etcd-secret | grep -o 'password^R^T[A-Za-z0-9]*'
# password^R^T7hQ2xLp9Vb4nK8mZr3Wd
exit
exit
minikube ssh -p cks-dojo -n cks-dojo -- sudo cat /tmp/keys > ./exam/course/15/keys
minikube ssh -p cks-dojo -n cks-dojo -- sudo cat /tmp/etcd-secret > ./exam/course/15/etcd-secret
echo 7hQ2xLp9Vb4nK8mZr3Wd > ./exam/course/15/password
k -n etcd-lab4 get secret db-root -o jsonpath='{.data.password}' | base64 -d   # cross-check
```

**Explanation:**

- The Kubernetes docs page "Encrypting Confidential Data at Rest" has the
  full `etcdctl get /registry/secrets/<namespace>/<name>` command. Search the
  docs for "encrypt data at rest".
- The kube-apiserver manifest has the certificate files for etcd in
  `--etcd-cafile`, `--etcd-certfile` and `--etcd-keyfile`. On a kubeadm
  cluster, they are below `/etc/kubernetes/pki/`.
- The etcd key of an object is `/registry/<resource>/<namespace>/<name>`.
  `--prefix --keys-only` lists all keys below a prefix.
- etcd stores a Secret as protobuf that starts with `k8s`. The values are
  plain bytes, not base64. Before the 20 characters of the password come two
  control bytes: field tag and length, here `^R^T`. Without encryption at rest,
  everyone who can read etcd or its backups can read all Secrets.

---

## Question 16 | Find the kill System Call

**Solution:**

```bash
k -n night-shift get pods -o wide    # all Pods on cks-dojo-m02
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
for c in $(crictl ps -q --label io.kubernetes.pod.namespace=night-shift); do
  pod=$(crictl inspect -o go-template --template '{{index .status.labels "io.kubernetes.pod.name"}}' $c)
  pid=$(crictl inspect -o go-template --template '{{.info.pid}}' $c)
  echo "== $pod ($pid)"
  timeout -s INT 10 strace -f -c -p $pid 2>&1 | grep -w kill
done
# == collector-6d9c8b7f5-abcde (812345)
# == forwarder-7f8d9c6b4-fghij (812401)
#   3.56    0.000023           7         5           kill
# == janitor-5c7b8d9f6-klmno (812466)
#  25.28    0.000067          33         3           kill
# == watchdog-8b6c7d5f9-pqrst (812520)
exit
exit
k -n night-shift scale deploy forwarder janitor --replicas 0
```

Step by step for one container:

```bash
crictl ps | grep forwarder
crictl inspect <container-id> | grep -m1 '"pid"'
strace -f -p <pid>    # watch for lines that start with kill(
```

**Explanation:**

- `crictl inspect` shows the PID of the container process on the node.
  `strace -p` attaches to it.
- `-f` traces all threads and child processes. A script that runs
  `/bin/kill` calls `kill` in a child process.
- `-c` prints a count per system call when strace stops. `timeout -s INT`
  stops it like Ctrl-C.
- `kill -0 1` sends no signal. It only checks that the process exists. It
  still uses the system call `kill`, so `janitor` breaks the policy too.
- Some processes call `kill` only every few seconds. If you see no hit, trace
  for longer.
- The Falco rule `Signal sent in container` of Question 9 finds the same
  Pods.

---

## Question 17 | Restrict Kernel Modules

**Solution:**

```bash
minikube ssh -p cks-dojo -n cks-dojo-m02
sudo -i
lsmod
# Module                  Size  Used by
# fakeowner             135168  -2
# ...
lsmod | tail -n +2 | awk '{print $1}' > /tmp/loaded-modules

cat > /etc/modprobe.d/cks-hardening.conf <<'CONF'
blacklist dccp
install dccp /bin/false
blacklist rds
install rds /bin/false
blacklist tipc
install tipc /bin/false
CONF

for m in dccp rds tipc; do modprobe -n -v $m; done
# install /bin/false
# install /bin/false
# install /sbin/modprobe --ignore-install tipc     <- another file wins

grep -r tipc /etc/modprobe.d /lib/modprobe.d /usr/lib/modprobe.d /run/modprobe.d 2>/dev/null
# /etc/modprobe.d/10-telco-gateway.conf:install tipc /sbin/modprobe --ignore-install tipc
sed -i '/^install tipc /d' /etc/modprobe.d/10-telco-gateway.conf
modprobe -n -v tipc
# install /bin/false
exit
exit
minikube ssh -p cks-dojo -n cks-dojo-m02 -- sudo cat /tmp/loaded-modules > ./exam/course/17/loaded-modules
```

**Explanation:**

- `lsmod` shows the content of `/proc/modules` as a table. The first line is
  the header. `lsmod | grep -w tipc` shows if one module is loaded.
- `lsmod` does not show modules that are built into the kernel. They are in
  `/lib/modules/$(uname -r)/modules.builtin`. A `modprobe.d` file cannot
  block them, and `modprobe -n -v` prints nothing for them.
- `blacklist tipc` stops only the automatic load by an alias. For example,
  the kernel asks for `net-pf-30` when a program opens a TIPC socket.
  `modprobe tipc` by name still loads the module.
- `install tipc /bin/false` makes modprobe run `/bin/false` instead of
  loading the module, so `modprobe tipc` fails too. CIS checks both:
  `modprobe -n -v tipc` prints `install /bin/false`, and `lsmod | grep tipc`
  prints nothing.
- modprobe reads all `.conf` files in `/lib/modprobe.d`, `/usr/lib/modprobe.d`,
  `/run/modprobe.d` and `/etc/modprobe.d`, sorted by file name. The first
  `install` line of a module wins. `10-telco-gateway.conf` comes before
  `cks-hardening.conf`. `modprobe -c | grep tipc` shows the merged
  configuration in this order.
- Delete only the `install tipc` line. The `blacklist` lines in the vendor
  file must stay.
- The configuration stops only new loads. A module that is loaded stays
  loaded. On a real node, stop its users and run `modprobe -r tipc` (or
  `rmmod tipc`). Also check `/etc/modules` and `/etc/modules-load.d/`, which
  load modules by name at boot. In cks-dojo, do not unload modules: the nodes
  share the kernel of your host.
