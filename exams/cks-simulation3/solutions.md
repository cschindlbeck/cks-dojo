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

k config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ./exam/course/3/ca.crt

SERVER=$(k config view --minify -o jsonpath='{.clusters[0].cluster.server}')
echo "curl -s --cacert ./exam/course/3/ca.crt -H \"Authorization: Bearer \$(cat ./exam/course/3/token)\" $SERVER/api/v1/namespaces/api-lab/pods" > ./exam/course/3/curl.sh
bash ./exam/course/3/curl.sh > ./exam/course/3/pods.json
```

If your kubeconfig refers to the CA by file name (`certificate-authority:`),
copy that file instead.

**Explanation:** `kubectl create token` asks the TokenRequest API for a bound
token. `--duration=1h` sets `exp - iat` to 3600 seconds. The kubeconfig holds
the CA certificate and the server URL. With `--cacert`, `curl` checks the
server certificate against the cluster CA, so `-k` is not needed. The token
goes into the `Authorization: Bearer` header. The Role of `inventory` allows
`get` and `list` on Pods in `api-lab`, so the call returns a `PodList`.

---
