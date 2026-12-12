#!/bin/bash
set -euo pipefail

EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$EXAM_DIR/exam.conf"
source "$REPO_ROOT/scripts/lib/seeded.sh"
source "$REPO_ROOT/scripts/lib/nodes.sh"
source "$REPO_ROOT/scripts/lib/falco.sh"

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

# Copies a template into exam/course when the target is missing or with
# --reset, and records it as seeded.
seed_template() {
	local src="$1" rel="$2"
	if [ "$RESET" = "true" ] || [ ! -f "$COURSE/$rel" ]; then
		cp "$EXAM_DIR/templates/$src" "$COURSE/$rel"
		mark_seeded "$rel"
	fi
}

# Prints n random characters from a character set. No pipe closes early, so
# it works also where SIGPIPE is ignored (GitHub Actions).
rand_chars() {
	local s
	s=$(head -c 4096 /dev/urandom | LC_ALL=C tr -dc "$1")
	printf '%s' "${s:0:$2}"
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

WAIT_DEPLOYS=()

setup_node_tools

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

# --- Question 13: privileged Pod manifest to scan, no live Pod ---
seed_template q13/pod.yaml 13/pod.yaml
"${KCTL[@]}" -n kubesec-lab delete pod kubesec-demo --ignore-not-found --wait

# --- Question 14: Deployment manifest to lint, no live Deployment ---
seed_template q14/deployment.yaml 14/deployment.yaml
"${KCTL[@]}" -n lint-lab delete deployment lint-demo --ignore-not-found --wait

# --- Question 15: fat Dockerfile, no image on the nodes, no Deployment ---
seed_template q15/Dockerfile 15/Dockerfile
seed_template q15/app.sh 15/app.sh
"${KCTL[@]}" -n image-lab delete deployment report --ignore-not-found --cascade=foreground --wait
"${KCTL[@]}" -n image-lab delete pods --all --ignore-not-found --wait
for n in "$CP_NODE" "$WORKER_NODE"; do
	node_run "$n" "sudo crictl rmi docker.io/cks/report:1.0 >/dev/null 2>&1 || true" >/dev/null
done

# --- Question 16: source tree with fake secrets, generated at setup time ---
# The values are random and never stored in the repo. Without --reset an
# existing tree stays, so earlier answers are kept.
if [ ! -f "$COURSE/16/.clean.sha256" ]; then
	app="$COURSE/16/app"
	rm -rf "$app"
	mkdir -p "$app/config" "$app/scripts" "$app/certs" "$app/src"
	cat >"$app/config/settings.py" <<EOF
import os

DEBUG = False
REGION = os.environ.get("REGION", "eu-central-1")
AWS_ACCESS_KEY_ID = "AKIA$(rand_chars 'A-Z2-7' 16)"
AWS_SECRET_ACCESS_KEY = "$(rand_chars 'A-Za-z0-9' 40)"
EOF
	cat >"$app/scripts/deploy.sh" <<EOF
#!/bin/sh
export GITHUB_TOKEN=ghp_$(rand_chars 'A-Za-z0-9' 36)
git push origin main
EOF
	openssl genrsa -out "$app/certs/dev.key" 2048 2>/dev/null
	printf '# Inventory service\n\nSmall demo service.\n' >"$app/README.md"
	printf 'flask==3.0.3\nrequests==2.32.3\n' >"$app/requirements.txt"
	printf 'def health():\n    return "ok"\n' >"$app/src/main.py"
	printf '[loggers]\nkeys=root\n' >"$app/config/logging.conf"
	(cd "$COURSE/16" && for f in app/README.md app/requirements.txt app/src/main.py app/config/logging.conf; do
		if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f"; else shasum -a 256 "$f"; fi
	done >.clean.sha256)
	(cd "$COURSE" && find 16/app -type f | sort) | while read -r f; do mark_seeded "$f"; done
	mark_seeded 16/.clean.sha256
fi

# --- Question 17: Falco with the default rules and JSON output off ---
# Same Falco as exam 2 Question 18: other Falco installs are removed, Helm
# resets the values, and the deleted ConfigMaps drop custom rules. The restart
# reloads the rules and clears old alerts. It runs only when the config
# changed or the logs hold alerts of the override.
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
		grep -q "Shell in container:" <<<"$falco_logs"; then
		echo "  Question 17: restarting Falco to drop changes from an earlier attempt..."
		"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout restart daemonset/falco
	fi
	"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout status daemonset/falco --timeout=300s
else
	echo "  WARNING: helm not found, Question 17 needs Falco (see PREREQUISITES.md)." >&2
fi
restore_seed "$SEED/q17-falco-lab3.yaml"
WAIT_DEPLOYS+=(falco-lab3/toolbox)

# --- Question 18: six bare Pods, four of them mutable ---
# apply creates the deleted Pods. Pods allow few changes, so if an earlier
# attempt changed one, create all of them again.
"${KCTL[@]}" apply -f "$SEED/q18-immutable-audit.yaml" || {
	"${KCTL[@]}" -n immutable-audit delete pods --all --grace-period=1
	"${KCTL[@]}" apply -f "$SEED/q18-immutable-audit.yaml"
}
"${KCTL[@]}" -n immutable-audit wait --for=condition=Ready pod --all --timeout=180s

# --- Question 19: reporter with Secret access, audit log of the token misuse ---
# replace keeps an existing ServiceAccount and its UID. The hash of the UID
# shows later whether the ServiceAccount was created again.
"${KCTL[@]}" -n payments delete rolebindings --all
restore_seed "$SEED/q19-payments.yaml"
q19_uid=$("${KCTL[@]}" -n payments get serviceaccount reporter -o jsonpath='{.metadata.uid}')
hash_answer "$q19_uid" >"$COURSE/19/.baseline"
mark_seeded 19/.baseline
cp "$EXAM_DIR/templates/q19/audit.log" "$COURSE/19/audit.log"
mark_seeded 19/audit.log

# --- Question 20: three Deployments, cache runs a renamed busybox nc ---
restore_seed "$SEED/q20-forensics-lab.yaml"
"${KCTL[@]}" -n forensics-lab rollout status deployment/cache --timeout=300s
q20_sum=""
for _ in $(seq 1 30); do
	q20_sum=$("${KCTL[@]}" -n forensics-lab exec deploy/cache -- sha256sum /bin/busybox 2>/dev/null | cut -d' ' -f1 || true)
	[[ "$q20_sum" =~ ^[0-9a-f]{64}$ ]] && break
	sleep 2
done
[[ "$q20_sum" =~ ^[0-9a-f]{64}$ ]] || {
	echo "Error: could not read the binary of Question 20 in deployment/cache" >&2
	exit 1
}
hash_answer "$q20_sum" >"$COURSE/20/.baseline"
mark_seeded 20/.baseline
WAIT_DEPLOYS+=(forensics-lab/api forensics-lab/worker)

# === END QUESTION SEED RESOURCES ===

# Wait for the seeded workloads, so the exam starts with running Pods.
for ref in "${WAIT_DEPLOYS[@]+"${WAIT_DEPLOYS[@]}"}"; do
	"${KCTL[@]}" -n "${ref%%/*}" rollout status "deployment/${ref#*/}" --timeout=300s
done

echo "Setup complete."
