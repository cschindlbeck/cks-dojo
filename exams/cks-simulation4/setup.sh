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
# If minikube ssh does not work and the driver is docker, the snippet runs
# through docker exec instead.
node_run() {
	local node="$1" snippet="$2"
	if minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- true </dev/null >/dev/null 2>&1; then
		minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "$snippet" </dev/null | tr -d '\r'
	elif [ "$(minikube profile list -o json 2>/dev/null | jq -r --arg p "$MINIKUBE_PROFILE" '.valid[] | select(.Name==$p) | .Config.Driver')" = "docker" ]; then
		docker exec "$node" bash -c "$snippet" </dev/null | tr -d '\r'
	else
		echo "Error: cannot reach node $node. Run ./cks-dojo.sh 4 recreate" >&2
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

# Prints a file as base64 on one line.
b64_file() {
	base64 <"$1" | tr -d '\n'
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
WARNINGS=()

setup_node_tools

# === QUESTION SEED RESOURCES (one block per question, appended below) ===

# --- Question 1: kubeconfig with three users, generated at setup time ---
# The certificates and the organization are new for each seeded file. The
# answers are stored as hashes. Without --reset an existing file stays.
if [ "$RESET" = "true" ] || [ ! -f "$COURSE/1/kubeconfig" ] || [ ! -f "$COURSE/1/.baseline" ]; then
	q1_tmp=$(mktemp -d)
	q1_org="audit-$(rand_chars 'a-z0-9' 6)"
	openssl req -x509 -newkey rsa:2048 -nodes -keyout "$q1_tmp/ca.key" -out "$q1_tmp/ca.crt" \
		-days 365 -subj "/CN=lab-ca" >/dev/null 2>&1
	for u in team-a auditor; do
		o="developers"
		[ "$u" = "auditor" ] && o="$q1_org"
		openssl req -newkey rsa:2048 -nodes -keyout "$q1_tmp/$u.key" -out "$q1_tmp/$u.csr" \
			-subj "/O=$o/CN=$u" >/dev/null 2>&1
		openssl x509 -req -in "$q1_tmp/$u.csr" -CA "$q1_tmp/ca.crt" -CAkey "$q1_tmp/ca.key" \
			-CAcreateserial -out "$q1_tmp/$u.crt" -days 365 >/dev/null 2>&1
	done
	cat >"$COURSE/1/kubeconfig" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: lab
    cluster:
      server: https://192.0.2.10:6443
      certificate-authority-data: $(b64_file "$q1_tmp/ca.crt")
users:
  - name: team-a
    user:
      client-certificate-data: $(b64_file "$q1_tmp/team-a.crt")
      client-key-data: $(b64_file "$q1_tmp/team-a.key")
  - name: team-b
    user:
      token: $(rand_chars 'a-z0-9' 6).$(rand_chars 'a-z0-9' 16)
  - name: auditor
    user:
      client-certificate-data: $(b64_file "$q1_tmp/auditor.crt")
      client-key-data: $(b64_file "$q1_tmp/auditor.key")
contexts:
  - name: team-a@lab
    context:
      cluster: lab
      user: team-a
      namespace: team-a
  - name: team-b@lab
    context:
      cluster: lab
      user: team-b
      namespace: team-b
  - name: auditor@lab
    context:
      cluster: lab
      user: auditor
current-context: team-b@lab
EOF
	q1_fp=$(openssl x509 -in "$q1_tmp/auditor.crt" -noout -fingerprint -sha256 | cut -d= -f2)
	printf 'cert=%s\norg=%s\n' "$(hash_answer "$q1_fp")" "$(hash_answer "$q1_org")" >"$COURSE/1/.baseline"
	rm -rf "$q1_tmp"
	mark_seeded 1/kubeconfig
	mark_seeded 1/.baseline
fi

# --- Question 2: kube-bench checks 1.1.12, 1.1.13 and 4.1.9 fail ---
"${KCTL[@]}" -n default delete job kube-bench-master kube-bench-node --ignore-not-found
q2_out=$(node_run "$CP_NODE" '
set -e
sudo userdel etcd >/dev/null 2>&1 || true
sudo groupdel etcd >/dev/null 2>&1 || true
sudo chown -R root:root /var/lib/minikube/etcd
sudo chmod 644 /etc/kubernetes/admin.conf
echo Q2_OK')
q2_out+=$'\n'$(node_run "$WORKER_NODE" '
set -e
sudo chown root:root /var/lib/kubelet/config.yaml
sudo chmod 644 /var/lib/kubelet/config.yaml
echo Q2_OK')
[ "$(grep -c Q2_OK <<<"$q2_out")" = "2" ] || {
	echo "Error: could not seed Question 2 on the nodes" >&2
	echo "$q2_out" >&2
	exit 1
}

# --- Question 3: Docker on the worker node without daemon.json ---
# Kubernetes uses containerd directly, so Docker changes do not touch Pods.
q3_out=$(node_run "$WORKER_NODE" '
set -e
sudo systemctl unmask docker.socket docker.service >/dev/null 2>&1
sudo systemctl reset-failed docker.service docker.socket >/dev/null 2>&1 || true
sudo systemctl start docker.socket docker.service
sudo docker rm -f web client >/dev/null 2>&1 || true
if [ -e /etc/docker/daemon.json ]; then
	sudo rm -f /etc/docker/daemon.json
	sudo systemctl restart docker
fi
sudo systemctl is-active --quiet docker
sudo docker image inspect busybox:1.36 >/dev/null 2>&1 || sudo docker pull -q busybox:1.36 >/dev/null || echo Q3_NO_IMAGE
echo Q3_OK')
grep -q Q3_OK <<<"$q3_out" || {
	echo "Error: could not start Docker on $WORKER_NODE for Question 3" >&2
	echo "$q3_out" >&2
	exit 1
}
grep -q Q3_NO_IMAGE <<<"$q3_out" &&
	WARNINGS+=("Question 3: could not pull busybox:1.36 into Docker on $WORKER_NODE. The question needs network.")

# --- Question 4: Secret with a trailing newline, a CA file for a new Secret ---
restore_seed "$SEED/q04-mail-relay.yaml"
"${KCTL[@]}" -n mail-relay delete secret relay-ca --ignore-not-found
if [ "$RESET" = "true" ] || [ ! -f "$COURSE/4/relay-ca.crt" ]; then
	q4_tmp=$(mktemp -d)
	openssl req -x509 -newkey rsa:2048 -nodes -keyout "$q4_tmp/ca.key" -out "$COURSE/4/relay-ca.crt" \
		-days 365 -subj "/CN=relay-ca" >/dev/null 2>&1
	rm -rf "$q4_tmp"
	mark_seeded 4/relay-ca.crt
fi

# --- Question 5: immutable Secret with the old password and its consumers ---
# An immutable Secret and a bare Pod allow no changes, so they are created again.
# The kubelet keeps an immutable Secret in its cache while a Pod on the node
# uses it, so all Pods must be gone before the Secret comes back.
"${KCTL[@]}" delete -f "$SEED/q05-orders.yaml" --ignore-not-found --grace-period=1 --cascade=foreground --wait
"${KCTL[@]}" -n orders delete pods --all --grace-period=1 --wait
"${KCTL[@]}" create --save-config -f "$SEED/q05-orders.yaml"
WAIT_DEPLOYS+=(orders/order-api)

# --- Question 6: credentials in a ConfigMap volume ---
"${KCTL[@]}" -n reporting delete secret app-data --ignore-not-found
restore_seed "$SEED/q06-reporting.yaml"
WAIT_DEPLOYS+=(reporting/report-ui)

# --- Questions 7 and 8: Cilium CRD, workloads, no CiliumNetworkPolicies ---
# Only the CRD is installed, so the API server validates the policies. Cilium
# does not run and enforces nothing.
if ! "${KCTL[@]}" get crd ciliumnetworkpolicies.cilium.io >/dev/null 2>&1; then
	"${KCTL[@]}" apply --server-side -f "$CILIUM_CRD_URL" >/dev/null || true
fi
# A new CRD is not served at once. kubectl wait cannot bridge this: it fails
# while the CRD has no status conditions yet.
cnp_served=false
if "${KCTL[@]}" get crd ciliumnetworkpolicies.cilium.io >/dev/null 2>&1; then
	for _ in $(seq 1 60); do
		if "${KCTL[@]}" get ciliumnetworkpolicies.cilium.io -A -o name >/dev/null 2>&1; then
			cnp_served=true
			break
		fi
		sleep 1
	done
fi
if [ "$cnp_served" = true ]; then
	for ns in edge ledger ledger-api legacy-zone; do
		"${KCTL[@]}" -n "$ns" delete ciliumnetworkpolicies.cilium.io --all --ignore-not-found
	done
else
	WARNINGS+=("Questions 7 and 8: could not install the CiliumNetworkPolicy CRD from $CILIUM_CRD_URL")
fi
restore_seed "$SEED/q07-edge.yaml"
restore_seed "$SEED/q08-ledger.yaml"
WAIT_DEPLOYS+=(edge/gateway edge/cache ledger/db ledger-api/api legacy-zone/batch)

# --- Question 9: Falco with the default rules only ---
# Same Falco as exams 2 and 3: other Falco installs are removed, Helm resets
# the values, and the deleted ConfigMaps drop custom rules. The restart reloads
# the rules and clears old alerts. It runs only when the config changed, custom
# rules were there, or the logs hold alerts of this question.
remove_falco "$MINIKUBE_PROFILE" "$FALCO_NAMESPACE"
if command -v helm >/dev/null 2>&1; then
	if ! helm show chart falcosecurity/falco --version "$FALCO_CHART_VERSION" >/dev/null 2>&1; then
		helm repo add falcosecurity https://falcosecurity.github.io/charts --force-update
		helm repo update falcosecurity
	fi
	falco_config_before=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get configmap falco -o jsonpath='{.data}' 2>/dev/null || true)
	falco_rules_before=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get configmap falco-rules -o jsonpath='{.data}' 2>/dev/null || true)
	"${KCTL[@]}" -n "$FALCO_NAMESPACE" delete configmap falco falco-rules --ignore-not-found
	helm --kube-context "$MINIKUBE_PROFILE" upgrade --install falco falcosecurity/falco \
		-n "$FALCO_NAMESPACE" --create-namespace --version "$FALCO_CHART_VERSION" --reset-values \
		--set driver.kind=modern_ebpf --set tty=true --wait --timeout 10m
	falco_config_after=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get configmap falco -o jsonpath='{.data}')
	falco_logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --tail=-1 2>/dev/null || true)
	if { [ -n "$falco_config_before" ] && [ "$falco_config_before" != "$falco_config_after" ]; } ||
		[ -n "$falco_rules_before" ] || grep -q ",keystore-" <<<"$falco_logs"; then
		echo "  Question 9: restarting Falco to drop changes from an earlier attempt..."
		"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout restart daemonset/falco
	fi
	"${KCTL[@]}" -n "$FALCO_NAMESPACE" rollout status daemonset/falco --timeout=300s
else
	WARNINGS+=("Question 9: helm not found, the question needs Falco (see PREREQUISITES.md).")
fi
restore_seed "$SEED/q09-falco-lab4.yaml"
WAIT_DEPLOYS+=(falco-lab4/keystore)

# --- Question 10: a wrong audit policy, kube-apiserver unchanged ---
# Setup does not edit the kube-apiserver manifest. It only reports audit flags
# from an earlier attempt (this exam, exam 1 or exam 2).
seed_template q10/policy.yaml 10/policy.yaml
q10_flags=$(node_run "$CP_NODE" \
	"sudo grep -oE -- '--audit-[a-z-]+=[^ ]+' /etc/kubernetes/manifests/kube-apiserver.yaml; echo GREP_OK")
grep -q GREP_OK <<<"$q10_flags" || {
	echo "Error: could not read the kube-apiserver manifest on $CP_NODE" >&2
	exit 1
}
q10_flags=$({ grep -v GREP_OK <<<"$q10_flags" || true; } | sort -u | tr '\n' ' ')
[ -n "$q10_flags" ] &&
	WARNINGS+=("Question 10: kube-apiserver already has audit flags: ${q10_flags}The question starts from them.")

# === END QUESTION SEED RESOURCES ===

# Wait for the seeded workloads, so the exam starts with running Pods.
for ref in "${WAIT_DEPLOYS[@]+"${WAIT_DEPLOYS[@]}"}"; do
	"${KCTL[@]}" -n "${ref%%/*}" rollout status "deployment/${ref#*/}" --timeout=300s
done
"${KCTL[@]}" -n orders wait --for=condition=Ready pod/order-sync --timeout=180s

for w in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
	echo "WARNING: $w" >&2
done
echo "Setup complete."
