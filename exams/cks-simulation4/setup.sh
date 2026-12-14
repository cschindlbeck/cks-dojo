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

# --- Question 11: Falco as a plain binary on the worker node, no unit, no Pod ---
# The binary, the config and the plugins come from the Falco image of Question
# 9. /etc/falco gets the image content again, so only the default rules are
# there. A Falco from an earlier attempt is stopped. The check of the mount
# namespace keeps the Falco Pods of Question 9 running.
# shellcheck disable=SC2016 # expands on the node
q11_out=$(node_run "$WORKER_NODE" "img=$FALCO_IMAGE"'
set -e
for p in $(pgrep -x falco || true); do
	if [ "$(sudo readlink /proc/$p/ns/mnt)" = "$(sudo readlink /proc/1/ns/mnt)" ]; then
		sudo kill "$p"
	fi
done
sudo crictl inspecti "$img" >/dev/null 2>&1 || sudo crictl pull "$img" >/dev/null
m=$(mktemp -d)
sudo ctr -n k8s.io images mount "$img" "$m" >/dev/null
rc=0
{
	sudo install -m 755 "$m/usr/bin/falco" /usr/bin/falco &&
		sudo rm -rf /etc/falco /usr/share/falco &&
		sudo mkdir -p /etc/falco /usr/share/falco &&
		sudo cp -a "$m/etc/falco/." /etc/falco/ &&
		sudo cp -a "$m/usr/share/falco/." /usr/share/falco/
} || rc=1
sudo ctr -n k8s.io images unmount --rm "$m" >/dev/null
rmdir "$m"
[ "$rc" = 0 ] && echo Q11_OK') || true
grep -q Q11_OK <<<"$q11_out" ||
	WARNINGS+=("Question 11: could not install Falco from $FALCO_IMAGE on $WORKER_NODE. The question needs network.")
restore_seed "$SEED/q11-shipyard.yaml"
WAIT_DEPLOYS+=(shipyard/crane shipyard/dock shipyard/pilot shipyard/tug)

# --- Question 12: ingress rules in atrium-core that need Pod labels ---
# The hash of the policies in atrium-core lets the scoring see changes there.
for ns in atrium atrium-core atrium-ext; do
	"${KCTL[@]}" -n "$ns" delete networkpolicies --all
done
restore_seed "$SEED/q12-atrium.yaml"
q12_np=$("${KCTL[@]}" -n atrium-core get networkpolicies -o json |
	jq -cS '[.items[] | {name: .metadata.name, spec}] | sort_by(.name)')
printf 'core=%s\n' "$(hash_answer "$q12_np")" >"$COURSE/12/.baseline"
mark_seeded 12/.baseline
WAIT_DEPLOYS+=(atrium/front-v1 atrium/front-v2 atrium/admin-tool atrium-core/core atrium-ext/ext)

# --- Question 13: five binaries, two do not match the listed checksums ---
# The content is fixed, so the checksums in questions.md stay valid.
# shellcheck disable=SC2016 # expands on the node
q13_out=$(node_run "$CP_NODE" '
set -e
d=/opt/cks/downloads
sudo rm -rf "$d"
sudo mkdir -p "$d"
for b in kube-apiserver kube-controller-manager kube-proxy kube-scheduler kubelet; do
	{ printf "#!/bin/sh\necho \"%s v1.37.0 (cks-dojo build)\"\nexit 0\n" "$b"; yes "$b" | head -c 200000; } |
		sudo tee "$d/$b" >/dev/null
	sudo chmod 755 "$d/$b"
done
cd "$d" && sha512sum kube-apiserver kube-controller-manager kube-proxy kube-scheduler kubelet') || true
q13_want="c5e47796824ca300774c61da1db8e88f35acbe87bbc3c6aa63041417761441ea172a5547e81c0ac5785b31ede9353902c0f2a0ac843b1583322fd992c14eba0f  kube-apiserver
9f0c44670deab923d455c5fd113f7e3a0f3ab10802c1430838f023228046815dc61d0ca3f41b00e18b319ac50eb7f9dcb802fed5bc29c44a06e22581e2acf41c  kube-controller-manager
b5bc500f4707ff4dc0e36cf0aab000642bd782053be5cd6a115eec75025d61a3f330cfd03d151ae580c9e1afc6685f57cb8e72a76a9bed8693dcb1a45e0f6f18  kube-proxy
1501ea1546b70a5fde34020de69d15afea82c6b40c7b7f82f46cdf332d3d2eceaaf17bdb7914cace463506917855d1af52fe626b0afd58d413b8a043f1cbdcdf  kube-scheduler
f6c7ff1d66bab4bb8df027a4702e87536371c7174f582a7d25b263c9b60f6f35aa3f6167c243e3069745ae3441e2938ac04ed12729023d46ae70a4aea5f9785e  kubelet"
[ "$q13_out" = "$q13_want" ] || {
	echo "Error: the binaries of Question 13 on $CP_NODE do not have the expected checksums" >&2
	echo "$q13_out" >&2
	exit 1
}

# --- Question 14: a pending CSR to decode, a CSR file and a template ---
# A new seed gets new names. The answers are stored as hashes. The
# CertificateSigningRequests of an earlier attempt are deleted.
for c in $("${KCTL[@]}" get csr -o name | grep '/ci-runner-' || true); do
	"${KCTL[@]}" delete "$c"
done
if [ "$RESET" = "true" ] || [ ! -f "$COURSE/14/request.csr" ] || [ ! -f "$COURSE/14/.legacy-agent.csr" ] ||
	[ ! -f "$COURSE/14/.baseline" ]; then
	q14_tmp=$(mktemp -d)
	q14_name="ci-runner-$(rand_chars 'a-z0-9' 6)"
	q14_user="agent-$(rand_chars 'a-z0-9' 6)"
	q14_group="ops-$(rand_chars 'a-z0-9' 4)"
	openssl req -newkey rsa:2048 -nodes -keyout "$q14_tmp/request.key" -out "$COURSE/14/request.csr" \
		-subj "/O=ci/CN=$q14_name" >/dev/null 2>&1
	openssl req -newkey rsa:2048 -nodes -keyout "$q14_tmp/legacy.key" -out "$COURSE/14/.legacy-agent.csr" \
		-subj "/O=$q14_group/CN=$q14_user" >/dev/null 2>&1
	rm -rf "$q14_tmp"
	cp "$EXAM_DIR/templates/q14/csr.yaml" "$COURSE/14/csr.yaml"
	printf 'name=%s\nuser=%s\ngroup=%s\n' "$(hash_answer "$q14_name")" "$(hash_answer "$q14_user")" \
		"$(hash_answer "$q14_group")" >"$COURSE/14/.baseline"
	for f in request.csr .legacy-agent.csr csr.yaml .baseline; do
		mark_seeded "14/$f"
	done
fi
seed_template q14/csr.yaml 14/csr.yaml
"${KCTL[@]}" delete csr legacy-agent --ignore-not-found
"${KCTL[@]}" create -f - <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: legacy-agent
spec:
  request: $(b64_file "$COURSE/14/.legacy-agent.csr")
  signerName: kubernetes.io/kube-apiserver-client
  usages:
    - client auth
EOF

# --- Question 15: Secrets to read from etcd, etcdctl on the control-plane node ---
# A new password for each setup. etcdctl comes from the etcd image.
"${KCTL[@]}" -n etcd-lab4 delete secrets --all
q15_pw=$(rand_chars 'A-Za-z0-9' 20)
"${KCTL[@]}" -n etcd-lab4 create secret generic db-root --from-literal=user=root --from-literal=password="$q15_pw"
"${KCTL[@]}" -n etcd-lab4 create secret generic api-token --from-literal=token="$(rand_chars 'a-z0-9' 32)"
"${KCTL[@]}" -n etcd-lab4 create secret generic smtp-relay --from-literal=user=relay \
	--from-literal=password="$(rand_chars 'A-Za-z0-9' 16)"
printf 'password=%s\n' "$(hash_answer "$q15_pw")" >"$COURSE/15/.baseline"
mark_seeded 15/.baseline
q15_img=$("${KCTL[@]}" -n kube-system get pods -l component=etcd -o jsonpath='{.items[0].spec.containers[0].image}')
# shellcheck disable=SC2016 # expands on the node
q15_out=$(node_run "$CP_NODE" "img=$q15_img"'
set -e
sudo crictl inspecti "$img" >/dev/null 2>&1 || sudo crictl pull "$img" >/dev/null
m=$(mktemp -d)
sudo ctr -n k8s.io images mount "$img" "$m" >/dev/null
rc=0
sudo install -m 755 "$m/usr/local/bin/etcdctl" /usr/local/bin/etcdctl || rc=1
sudo ctr -n k8s.io images unmount --rm "$m" >/dev/null
rmdir "$m"
[ "$rc" = 0 ] && echo Q15_OK') || true
grep -q Q15_OK <<<"$q15_out" || WARNINGS+=("Question 15: could not install etcdctl from $q15_img on $CP_NODE.")

# --- Question 16: Pods that call kill, strace on the worker node ---
# shellcheck disable=SC2016 # expands on the node
q16_out=$(node_run "$WORKER_NODE" '
if ! command -v strace >/dev/null 2>&1; then
	{ sudo apt-get update -qq &&
		sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends strace; } \
		>/tmp/cks-dojo-strace.log 2>&1 || echo Q16_NO_STRACE
fi
echo Q16_OK') || true
if ! grep -q Q16_OK <<<"$q16_out" || grep -q Q16_NO_STRACE <<<"$q16_out"; then
	WARNINGS+=("Question 16: could not install strace on $WORKER_NODE (log: /tmp/cks-dojo-strace.log). The question needs network once.")
fi
restore_seed "$SEED/q16-night-shift.yaml"
WAIT_DEPLOYS+=(night-shift/collector night-shift/forwarder night-shift/janitor night-shift/watchdog)

# --- Question 17: kernel modules, a vendor file in /etc/modprobe.d wins for tipc ---
# Only config files change. The node shares the kernel of the host, so no
# module is loaded or unloaded.
# shellcheck disable=SC2016 # expands on the node
q17_out=$(node_run "$WORKER_NODE" '
set -e
sudo find /etc/modprobe.d -maxdepth 1 -name "*.conf" -delete
printf "%s\n" "# Vendor defaults for the telco gateway" "blacklist pcspkr" "blacklist floppy" \
	"# The SIGTRAN gateway needs TIPC. Keep it loadable." \
	"install tipc /sbin/modprobe --ignore-install tipc" |
	sudo tee /etc/modprobe.d/10-telco-gateway.conf >/dev/null
echo Q17_OK
lsmod | tail -n +2 | cut -d" " -f1') || true
if grep -q Q17_OK <<<"$q17_out"; then
	# Hash of the loaded modules now. Scoring also accepts this list, in case
	# a module loads or unloads after the answer.
	printf 'modules=%s\n' "$(hash_answer "$(awk 'f && NF; /^Q17_OK$/ { f = 1 }' <<<"$q17_out" | LC_ALL=C sort -u)")" \
		>"$COURSE/17/.baseline"
	mark_seeded 17/.baseline
else
	WARNINGS+=("Question 17: could not write /etc/modprobe.d/ on $WORKER_NODE.")
fi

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
