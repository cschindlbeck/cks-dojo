#!/bin/bash
set -euo pipefail

EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$EXAM_DIR/exam.conf"
source "$REPO_ROOT/scripts/lib/falco.sh"
source "$REPO_ROOT/scripts/lib/seeded.sh"
source "$REPO_ROOT/scripts/lib/nodes.sh"

KCTL=(kubectl --context "$MINIKUBE_PROFILE")
SEED="$EXAM_DIR/manifests/setup"
COURSE="$REPO_ROOT/exam/course"
CP_NODE="$MINIKUBE_PROFILE"
WORKER_NODE="${MINIKUBE_PROFILE}-m02"

# Puts the objects of a seed manifest back to exactly this content, one
# object at a time: replace for an existing object, create for a missing one.
# replace sends the full object, so it removes fields that were added later.
# apply is not used: it merges the seed into the answer, and a merge like
# privileged plus allowPrivilegeEscalation=false is invalid. An unchanged Pod
# template does not restart Pods.
restore_seed() {
	local tmp doc
	tmp=$(mktemp -d)
	awk -v d="$tmp" 'BEGIN { n = 0 } /^---$/ { n++; next } { print > sprintf("%s/%03d.yaml", d, n) }' "$1"
	for doc in "$tmp"/*.yaml; do
		if "${KCTL[@]}" get -f "$doc" >/dev/null 2>&1; then
			"${KCTL[@]}" replace --save-config -f "$doc"
		else
			"${KCTL[@]}" create --save-config -f "$doc"
		fi
	done
	rm -rf "$tmp"
}

# Runs a shell snippet on a node and prints its output without CR characters.
node_sh() {
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$1" -- "$2" | tr -d '\r'
}

RESET=false
for arg in "$@"; do
	case "$arg" in
	--reset) RESET=true ;;
	*)
		echo "Error: unknown option '$arg' (expected '--reset')" >&2
		exit 1
		;;
	esac
done

echo "Setting up $EXAM_NAME on minikube profile '$MINIKUBE_PROFILE'..."
require_cluster

for ns in "${EXAM_NAMESPACES[@]}"; do
	"${KCTL[@]}" create namespace "$ns" --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
done

mkdir -p "$COURSE"
for i in $(seq 1 "$TOTAL_QUESTIONS"); do
	if [ "$RESET" = "true" ]; then
		# Remove answer files from a previous attempt, so stale evidence
		# cannot earn points on a fresh run.
		find "$COURSE/$i" -mindepth 1 -delete 2>/dev/null || true
	fi
	mkdir -p "$COURSE/$i"
done

setup_node_tools

# === QUESTION SEED RESOURCES (one block per question, appended below) ===

# --- Question 1: heron workload without NetworkPolicies ---
"${KCTL[@]}" -n heron delete networkpolicies --all
restore_seed "$SEED/q01-heron.yaml"

# --- Question 2: shop Service, certificate and key, no Ingress yet ---
"${KCTL[@]}" -n kestrel delete ingresses --all
"${KCTL[@]}" -n kestrel delete secret shop-tls --ignore-not-found
restore_seed "$SEED/q02-kestrel.yaml"
if [ ! -s "$COURSE/2/tls.crt" ] || [ ! -s "$COURSE/2/tls.key" ]; then
	openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=shop.cks.local" \
		-addext "subjectAltName=DNS:shop.cks.local" \
		-keyout "$COURSE/2/tls.key" -out "$COURSE/2/tls.crt" 2>/dev/null
	mark_seeded 2/tls.key
	mark_seeded 2/tls.crt
fi

# --- Question 3: copies of the Kubernetes binaries, kubectl tampered, no quarantine ---
# The checksums come from the untouched binaries that minikube installed.
# shellcheck disable=SC2016 # Expands on the node, not here.
Q3_SEED='
set -e
src=$(ls -d /var/lib/minikube/binaries/v* | sort -V | tail -n1)
sudo rm -rf /opt/cks/binaries /opt/cks/quarantine
sudo mkdir -p /opt/cks/binaries
for b in kubeadm kubectl kubelet; do
	sudo cp "$src/$b" /opt/cks/binaries/$b
done
cd "$src" && sha512sum kubeadm kubectl kubelet
printf "\n#patched\n" | sudo tee -a /opt/cks/binaries/kubectl >/dev/null
'
node_sh "$WORKER_NODE" "$Q3_SEED" | grep -E '^[0-9a-f]{128}  kube' >"$COURSE/3/release-sha512.txt"
if [ "$(wc -l <"$COURSE/3/release-sha512.txt" | tr -d ' ')" != "3" ]; then
	echo "Error: could not prepare the binaries for Question 3 on $WORKER_NODE" >&2
	exit 1
fi
mark_seeded 3/release-sha512.txt

# --- Question 4: osprey without RBAC and without the CSR of jane ---
"${KCTL[@]}" delete csr jane --ignore-not-found
"${KCTL[@]}" -n osprey delete rolebindings,roles --all
restore_seed "$SEED/q04-osprey.yaml"

# --- Question 5: vault-agent with the default token mount ---
restore_seed "$SEED/q05-puffin.yaml"

# --- Question 6: over-privileged Role app-manager ---
"${KCTL[@]}" -n magpie delete rolebindings,roles --all
restore_seed "$SEED/q06-magpie.yaml"

# --- Question 7: SUID copy of find and a world-writable kubelet config ---
grep -q Q7_OK < <(node_sh "$WORKER_NODE" "sudo mkdir -p /usr/local/sbin && sudo install -o root -g root -m 4755 /usr/bin/find /usr/local/sbin/sys-health && sudo chmod 666 /var/lib/kubelet/config.yaml && echo Q7_OK") || {
	echo "Error: could not seed Question 7 on $WORKER_NODE" >&2
	exit 1
}

# --- Question 8: a second UID 0 account and passwordless sudo for ci-agent ---
# shellcheck disable=SC2016 # Expands on the node, not here.
Q8_SEED='
set -e
getent passwd sysbackup >/dev/null || sudo /usr/sbin/useradd -o -u 0 -g 0 -M -N -d /root -s /bin/bash sysbackup
getent passwd ci-agent >/dev/null || sudo /usr/sbin/useradd -m -s /bin/bash ci-agent
echo "ci-agent ALL=(ALL) NOPASSWD: ALL" | sudo tee /etc/sudoers.d/90-ci-agent >/dev/null
sudo chmod 440 /etc/sudoers.d/90-ci-agent
echo Q8_OK
'
grep -q Q8_OK < <(node_sh "$WORKER_NODE" "$Q8_SEED") || {
	echo "Error: could not seed Question 8 on $WORKER_NODE" >&2
	exit 1
}

# --- Question 9: restricted namespace with a non-compliant Deployment ---
# Delete the Deployment first: during a rolling update, the Pods of an earlier
# answer keep running while admission rejects the new ones.
"${KCTL[@]}" label namespace egret --overwrite \
	pod-security.kubernetes.io/enforce=restricted pod-security.kubernetes.io/enforce-version=latest
"${KCTL[@]}" -n egret delete deployment legacy-api --ignore-not-found --cascade=foreground
"${KCTL[@]}" create --save-config -f "$SEED/q09-egret.yaml"

# --- Question 10: privileged nginx with extra capabilities ---
restore_seed "$SEED/q10-wren.yaml"

# --- Question 11: Secrets without scoped RBAC ---
# An immutable Secret cannot become mutable again, so create it again.
"${KCTL[@]}" -n robin delete rolebindings,roles --all
"${KCTL[@]}" -n robin delete secret app-token --ignore-not-found
restore_seed "$SEED/q11-robin.yaml"

# --- Question 12: six Pods, four of them violate baseline ---
# Remove the Pod Security labels first, so the violating Pods can be created.
"${KCTL[@]}" label namespace pelican \
	pod-security.kubernetes.io/enforce- pod-security.kubernetes.io/enforce-version- \
	pod-security.kubernetes.io/warn- pod-security.kubernetes.io/warn-version- \
	pod-security.kubernetes.io/audit- pod-security.kubernetes.io/audit-version-
# apply creates the deleted Pods. Pods allow few changes, so if an earlier
# attempt changed one, create all of them again.
"${KCTL[@]}" apply -f "$SEED/q12-pelican.yaml" || {
	"${KCTL[@]}" -n pelican delete pods --all --grace-period=1
	"${KCTL[@]}" apply -f "$SEED/q12-pelican.yaml"
}

# --- Question 13: nginx by tag ---
restore_seed "$SEED/q13-finch.yaml"

# --- Question 14: two vulnerable images and one clean image ---
restore_seed "$SEED/q14-plover.yaml"

# --- Question 15: no admission policy for starling yet ---
# Delete the binding first, so the policy is never bound to nothing.
"${KCTL[@]}" delete validatingadmissionpolicybinding deny-latest-tag-binding --ignore-not-found
"${KCTL[@]}" delete validatingadmissionpolicy deny-latest-tag --ignore-not-found

# --- Question 17: kube-apiserver audit flags from an earlier attempt ---
# Setup does not edit the kube-apiserver manifest. It only warns at the end.
APISERVER_LEFTOVERS=$(node_sh "$CP_NODE" \
	"sudo grep -oE -- '--audit-(policy-file|log-path)=[^ ]+' /etc/kubernetes/manifests/kube-apiserver.yaml; echo GREP_OK")
if ! grep -q GREP_OK <<<"$APISERVER_LEFTOVERS"; then
	echo "Error: could not read the kube-apiserver manifest on $CP_NODE" >&2
	exit 1
fi
APISERVER_LEFTOVERS=$({ grep -v GREP_OK <<<"$APISERVER_LEFTOVERS" || true; } | sort -u | tr '\n' ' ')
if [ -z "$APISERVER_LEFTOVERS" ]; then
	node_sh "$CP_NODE" "sudo rm -rf /etc/kubernetes/audit"
fi
"${KCTL[@]}" -n raven delete pods --all --grace-period=1

# --- Question 18: Falco without custom rules, and the owl workloads ---
# Other exams install their own Falco (exam 1 Question 11 in namespace
# lemur). Remove it, so only this Falco runs. A Falco of this exam that is
# already there is kept: Helm resets its values and the deleted ConfigMaps
# (custom rules from an earlier attempt). The restart reloads the rules and
# clears old alerts from the logs. It runs only when the config changed or the
# logs hold alerts of the custom rule.
remove_falco "$MINIKUBE_PROFILE" "$FALCO_NAMESPACE"
if command -v helm >/dev/null 2>&1; then
	if ! helm show chart falcosecurity/falco --version "$FALCO_CHART_VERSION" >/dev/null 2>&1; then
		helm repo add falcosecurity https://falcosecurity.github.io/charts --force-update
		helm repo update falcosecurity
	fi
	falco_config_before=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get configmap falco -o jsonpath='{.data}' 2>/dev/null || true)
	"${KCTL[@]}" -n "$FALCO_NAMESPACE" delete configmap falco falco-rules --ignore-not-found
	helm --kube-context "$MINIKUBE_PROFILE" upgrade --install falco falcosecurity/falco \
		-n "$FALCO_NAMESPACE" --create-namespace --version "$FALCO_CHART_VERSION" --reset-values \
		--set driver.kind=modern_ebpf --set tty=true --wait --timeout 10m
	falco_config_after=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get configmap falco -o jsonpath='{.data}')
	falco_logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --tail=-1 2>/dev/null || true)
	if { [ -n "$falco_config_before" ] && [ "$falco_config_before" != "$falco_config_after" ]; } ||
		grep -q "Package manager run in container" <<<"$falco_logs"; then
		echo "  Question 18: restarting Falco to drop changes from an earlier attempt..."
		"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout restart daemonset/falco
	fi
	"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout status daemonset/falco --timeout=300s
else
	echo "  WARNING: helm not found, Question 18 needs Falco (see PREREQUISITES.md)." >&2
fi
restore_seed "$SEED/q18-owl.yaml"

# --- Question 19: RoleBindings in stork and the audit log to investigate ---
"${KCTL[@]}" -n stork delete rolebindings --all
restore_seed "$SEED/q19-stork.yaml"
cp "$EXAM_DIR/templates/q19/audit.log" "$COURSE/19/audit.log"
mark_seeded 19/audit.log

# --- Question 20: three web servers, one with a bind shell ---
"${KCTL[@]}" -n ibis delete networkpolicies --all
restore_seed "$SEED/q20-ibis.yaml"

# Wait for the seeded workloads, so the exam starts with running Pods.
for ref in heron/app kestrel/shop osprey/dev-app puffin/vault-agent wren/edge-proxy \
	finch/pinned-web plover/web-legacy plover/proxy-old plover/sidecar \
	owl/shop-web owl/shop-api owl/shop-worker \
	ibis/web-a ibis/web-b ibis/web-c; do
	"${KCTL[@]}" -n "${ref%%/*}" rollout status "deployment/${ref#*/}" --timeout=300s
done

# === END QUESTION SEED RESOURCES ===

echo "Setup complete."

if [ -n "$APISERVER_LEFTOVERS" ]; then
	echo
	echo "WARNING: kube-apiserver still has audit flags from an earlier attempt: $APISERVER_LEFTOVERS" >&2
	echo "Question 17 starts from these flags, not from a clean kube-apiserver." >&2
	echo "For a clean cluster, run: ./cks-dojo.sh <n> recreate" >&2
fi
