# Prerequisites

cks-dojo targets a dedicated, local, multi-node minikube cluster. It never touches
any other minikube profile you may already have running.

## Required tools

- `kubectl`
- `minikube` (>= 1.30)
- `helm` (exam 1: you deploy Falco in question 11. Exams 2, 3 and 4: setup
  installs Falco (question 18, question 17 and question 9) from the
  `falcosecurity` chart repository, which it adds if it is missing. Exam 3
  question 17 and exam 4 question 9 also use `helm upgrade`)
- `trivy` CLI (exam 1: questions 9 and 18, exam 2: questions 14 and 16, exam 3:
  question 16): `brew install trivy` or see https://aquasecurity.github.io/trivy/.
  The scoring of exam 3 question 16 runs `trivy fs --scanners secret` again.
  Without trivy, this question gets at most 4 of 8 points.
- `kube-linter` (exam 3, question 14): `brew install kube-linter`. The scoring
  needs it. Without it, the question gets at most 1 of 7 points.
- `kubesec` (exam 3, question 13), for you to run. The scoring does not need
  it. There is no Homebrew formula, and the Docker image is amd64 only. Install
  it with `go install github.com/controlplaneio/kubesec/v2@latest`.
- `openssl` (exam 2: setup makes a test certificate, and question 4 needs a key and a CSR.
  Exam 4: setup makes certificates for questions 1 and 4)
- `jq` (used by the scoring of several questions): `brew install jq` or see https://jqlang.org/

`kube-bench` (question 6) runs as a Kubernetes Job using the official
`aquasec/kube-bench` image, no local install needed.

## Exam UI

The browser exam UI (`./cks-dojo.sh <n> exam`) needs a few more tools. `setup`,
`score` and `recreate` work without them.

- Go (version in `ui/go.mod`). `cks-dojo.sh` builds `bin/cks-dojo-ui` with it.
  The first build downloads three Go modules, so it needs network access once.
- bash 4.1 or later, plus bash-completion v2. macOS ships bash 3.2, and kubectl
  completion needs 4.1 or later. Install both: `brew install bash bash-completion@2`
- `vim` and `nano`. The exam shell warns at start if one is missing.

Good to know for the exam UI:

- After a server restart, a practice session comes back paused. Resume it in
  the browser.
- Laptop sleep counts as exam time in strict mode and in a practice session
  that is not paused.
- Stay in the shell that the UI gives you. A nested login shell or tmux inside
  the exam shell can load your own profile, and with it a global `KUBECONFIG`.
- The exam shell keeps its own history file in `exam/.session/`.

## Start the cluster

```bash
minikube start -p cks-dojo --nodes 2 --cni=calico --kubernetes-version=stable
```

This creates a 2-node cluster (one control-plane node named `cks-dojo`, one worker
named `cks-dojo-m02`) on its own profile, isolated from any other minikube cluster
on your machine. Allocate enough resources to Docker/your VM driver to run this
alongside anything else you have (4+ CPUs / 8+ GB RAM recommended for this profile).

Like the hosts of the real exam, both nodes get `vim`, and `kubectl` with the
`k` alias and bash completion, for root and for the `minikube ssh` user. The
node image has only a minimal `vi` and no bash-completion. On the first `setup`
after `minikube start` or `recreate`, the setup installs them with `apt-get`,
so the nodes need network access once. Without network, the setup prints a
warning and you use `vi` and kubectl without completion.

Optional: add `--keep-context` if you do not want minikube to switch your
current kubectl context to `cks-dojo`. The exam UI works either way, because its
shells use their own kubeconfig.

Verify:

```bash
kubectl --context cks-dojo get nodes -o wide
# expect 2 Ready nodes

kubectl --context cks-dojo -n kube-system get pods | grep calico
# expect calico-node / calico-kube-controllers pods Running
```

## Troubleshooting: Calico `Unauthorized` on a long-running cluster

If the cluster runs for weeks, new pods on a node can get stuck in
`ContainerCreating`. The pod events then show:

```
plugin type="calico" failed (add): error getting ClusterInformation: connection is unauthorized: Unauthorized
```

The Calico CNI plugin on that node can no longer authenticate to the API server.
Scoring checks that start test pods (question 2) then fail although the solution is
correct. Restart the `calico-node` pod on the affected node to renew its credentials:

```bash
kubectl --context cks-dojo -n kube-system get pods -o wide | grep calico-node
kubectl --context cks-dojo -n kube-system delete pod <calico-node-pod-on-affected-node>
kubectl --context cks-dojo -n kube-system rollout status ds/calico-node
```

Scoring deletes its own leftover test pods before each run, so an interrupted
scoring run needs no manual cleanup.

If the problem comes back, recreate the cluster (see "Tearing down" below).

## Exam 3: broken sshd on the worker node

Exam 3 question 7 changes sshd on `cks-dojo-m02`. If sshd is broken,
`minikube ssh` fails and the exam 1 and exam 2 setups stop. The exam 3 setup repairs sshd.
With the docker driver, it falls back to `docker exec` when `minikube ssh`
does not work. Other drivers need `./cks-dojo.sh 3 recreate`.

## Known limitation: AppArmor

AppArmor is not exercised by this exam. It's a Linux kernel feature loaded into
whatever kernel actually runs the container; on Mac/Windows, minikube nodes run
inside Docker Desktop's VM, which typically has no AppArmor support. seccomp is
used instead throughout, since it behaves identically on every supported host.

## Tearing down

```bash
minikube stop -p cks-dojo    # pause
minikube delete -p cks-dojo  # remove entirely
```

To get a clean cluster in one step, run `./cks-dojo.sh 1 recreate` from the repo
root. It deletes the profile and starts it again with the same flags as above
(kept in `MINIKUBE_START_ARGS` in `exams/cks-simulation1/exam.conf`).
