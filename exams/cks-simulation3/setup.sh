#!/bin/bash
set -euo pipefail

EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$EXAM_DIR/exam.conf"
source "$REPO_ROOT/scripts/lib/seeded.sh"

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
# If minikube ssh does not work (for example a broken sshd) and the driver is
# docker, the snippet runs through docker exec instead.
node_run() {
	local node="$1" snippet="$2"
	if minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- true </dev/null >/dev/null 2>&1; then
		minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "$snippet" </dev/null | tr -d '\r'
	elif [ "$(minikube profile list -o json 2>/dev/null | jq -r --arg p "$MINIKUBE_PROFILE" '.valid[] | select(.Name==$p) | .Config.Driver')" = "docker" ]; then
		docker exec "$node" bash -c "$snippet" </dev/null | tr -d '\r'
	else
		echo "Error: cannot reach node $node. Run ./cks-dojo.sh 3 recreate" >&2
		return 1
	fi
}

# Prints the sha256 hex digest of a value.
hash_answer() {
	if command -v sha256sum >/dev/null 2>&1; then
		printf '%s' "$1" | sha256sum | cut -d' ' -f1
	else
		printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
	fi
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

WAIT_DEPLOYS=()

# === QUESTION SEED RESOURCES (one block per question, appended below) ===

# --- Question 1: tenant workloads without NetworkPolicies ---
restore_seed "$SEED/q01-tenants.yaml"
"${KCTL[@]}" -n tenant-a delete networkpolicy --all --ignore-not-found
WAIT_DEPLOYS+=(tenant-a/api tenant-b/web observability/prometheus)

# --- Question 2: static Pod manifests without --profiling, no old kube-bench Job ---
"${KCTL[@]}" -n default delete job kube-bench --ignore-not-found
# shellcheck disable=SC2016 # the snippet runs on the node
node_run "$CP_NODE" '
set -e
dir=/etc/kubernetes/cks-dojo-orig
sudo mkdir -p "$dir"
for c in kube-controller-manager kube-scheduler; do
	m=/etc/kubernetes/manifests/$c.yaml
	if [ ! -f "$dir/$c.yaml" ]; then
		if sudo grep -q -- --profiling "$m"; then
			echo "Error: $m already has --profiling, no clean backup possible" >&2
			exit 1
		fi
		sudo cp -p "$m" "$dir/$c.yaml"
	fi
	if ! sudo cmp -s "$m" "$dir/$c.yaml"; then
		sudo cp -p "$dir/$c.yaml" "$m"
		echo "restored $c"
	fi
done'
for c in kube-controller-manager kube-scheduler; do
	for _ in $(seq 1 60); do
		"${KCTL[@]}" -n kube-system get pod "$c-$CP_NODE" -o json 2>/dev/null |
			jq -e '(.status.conditions // [] | any(.type == "Ready" and .status == "True"))
				and ([.spec.containers[0].command[] | select(startswith("--profiling"))] | length == 0)' >/dev/null 2>&1 && break
		sleep 3
	done
	"${KCTL[@]}" -n kube-system get pod "$c-$CP_NODE" -o json |
		jq -e '.status.conditions | any(.type == "Ready" and .status == "True")' >/dev/null ||
		{
			echo "Error: $c is not Ready" >&2
			exit 1
		}
done

# --- Question 3: api-lab ServiceAccount, Role and workload ---
restore_seed "$SEED/q03-api-lab.yaml"
WAIT_DEPLOYS+=(api-lab/inventory-app)

# --- Question 4: no bootstrap token, no node-bootstrapper binding ---
"${KCTL[@]}" -n kube-system delete secret bootstrap-token-dojo42 --ignore-not-found
"${KCTL[@]}" delete clusterrolebinding cks-workers-node-bootstrapper --ignore-not-found

# --- Question 5: sre group with cluster-wide edit ---
restore_seed "$SEED/q05-sre.yaml"
for ns in sre-prod sre-staging; do
	"${KCTL[@]}" -n "$ns" delete rolebinding sre-view sre-staging-edit --ignore-not-found
done
"${KCTL[@]}" delete clusterrolebinding sre-node-reader --ignore-not-found
"${KCTL[@]}" delete clusterrole node-reader --ignore-not-found

# --- Question 6: ops-bot with a too broad ClusterRole ---
restore_seed "$SEED/q06-platform.yaml"

# --- Question 7: legacy sshd drop-in and a backdoor key on the worker node ---
key_dir=$(mktemp -d)
ssh-keygen -q -t ed25519 -N "" -C "backdoor@203.0.113.66" -f "$key_dir/k"
backdoor_key=$(cat "$key_dir/k.pub")
rm -rf "$key_dir"
q7_out=$(node_run "$WORKER_NODE" "
set -e
cfg=/etc/ssh/sshd_config
[ -f \$cfg.cks-dojo-orig ] || sudo cp -p \$cfg \$cfg.cks-dojo-orig
sudo cp -p \$cfg.cks-dojo-orig \$cfg
sudo rm -f /etc/ssh/sshd_config.d/*.conf
printf 'PermitRootLogin yes\\nPasswordAuthentication yes\\nPermitEmptyPasswords yes\\nMaxAuthTries 10\\n' | sudo tee /etc/ssh/sshd_config.d/10-legacy.conf >/dev/null
sudo mkdir -p /root/.ssh
sudo chmod 700 /root/.ssh
sudo touch /root/.ssh/authorized_keys
sudo chmod 600 /root/.ssh/authorized_keys
sudo sed -i '/backdoor@203.0.113.66/d' /root/.ssh/authorized_keys
echo '$backdoor_key' | sudo tee -a /root/.ssh/authorized_keys >/dev/null
sudo mkdir -p /run/sshd
sudo sshd -t || { echo Q7_SSHD_INVALID; exit 1; }
if sudo systemctl is-active --quiet ssh; then sudo systemctl reload ssh; else sudo systemctl restart ssh; fi
echo Q7_OK")
grep -q Q7_OK <<<"$q7_out" || {
	echo "Error: could not seed Question 7 on $WORKER_NODE" >&2
	echo "$q7_out" >&2
	exit 1
}

# --- Question 8: Unconfined sandbox-tool, no seccomp profile on the nodes ---
for n in "$CP_NODE" "$WORKER_NODE"; do
	node_run "$n" "sudo rm -f /var/lib/kubelet/seccomp/profiles/no-unshare.json; sudo mkdir -p /var/lib/kubelet/seccomp/profiles" >/dev/null
done
restore_seed "$SEED/q08-seccomp-lab.yaml"
WAIT_DEPLOYS+=(seccomp-lab/sandbox-tool)

# --- Question 9: tenant-quota without quota and limit range ---
"${KCTL[@]}" -n tenant-quota delete resourcequotas,limitranges --all --ignore-not-found
restore_seed "$SEED/q09-tenant-quota.yaml"
WAIT_DEPLOYS+=(tenant-quota/worker)

# --- Question 10: DB password in a ConfigMap, no Secret ---
"${KCTL[@]}" -n config-lab delete secret billing-db --ignore-not-found
restore_seed "$SEED/q10-config-lab.yaml"
WAIT_DEPLOYS+=(config-lab/billing)

# --- Question 11: WireGuard off, server and client on different nodes ---
"${KCTL[@]}" patch felixconfiguration.crd.projectcalico.org default --type=json \
	-p '[{"op":"remove","path":"/spec/wireguardEnabled"}]' >/dev/null 2>&1 || true
for _ in $(seq 1 60); do
	keys=$("${KCTL[@]}" get nodes -o json | jq '[.items[].metadata.annotations["projectcalico.org/WireguardPublicKey"] // empty] | length')
	[ "$keys" = "0" ] && break
	sleep 2
done
[ "$keys" = "0" ] || {
	echo "Error: WireGuard public keys are still on the nodes after 120 s" >&2
	exit 1
}
restore_seed "$SEED/q11-crypto-lab.yaml"
WAIT_DEPLOYS+=(crypto-lab/server crypto-lab/client)

# --- Question 12: report-gen runs as root ---
restore_seed "$SEED/q12-share-lab.yaml"
WAIT_DEPLOYS+=(share-lab/report-gen)

# === END QUESTION SEED RESOURCES ===

# Wait for the seeded workloads, so the exam starts with running Pods.
for ref in "${WAIT_DEPLOYS[@]+"${WAIT_DEPLOYS[@]}"}"; do
	"${KCTL[@]}" -n "${ref%%/*}" rollout status "deployment/${ref#*/}" --timeout=300s
done

echo "Setup complete."
