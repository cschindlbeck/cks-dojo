#!/bin/bash
set -euo pipefail

EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$EXAM_DIR/exam.conf"
source "$REPO_ROOT/scripts/lib/falco.sh"
source "$REPO_ROOT/scripts/lib/seeded.sh"
source "$REPO_ROOT/scripts/lib/nodes.sh"

KCTL=(kubectl --context "$MINIKUBE_PROFILE")

# Puts the objects of a seed manifest back to exactly this content. apply
# creates missing objects, but keeps fields that were added later with
# `kubectl patch` or `kubectl edit`. replace sends the full object, so it
# removes those fields. An unchanged Pod template does not restart Pods.
restore_seed() {
	"${KCTL[@]}" apply -f "$1"
	"${KCTL[@]}" replace --save-config -f "$1"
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
require_api_server

for ns in "${EXAM_NAMESPACES[@]}"; do
	"${KCTL[@]}" create namespace "$ns" --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
done

mkdir -p "$REPO_ROOT/exam/course"
for i in $(seq 1 "$TOTAL_QUESTIONS"); do
	if [ "$RESET" = "true" ]; then
		# Remove answer files from a previous attempt, so stale evidence
		# cannot earn points on a fresh run.
		find "$REPO_ROOT/exam/course/$i" -mindepth 1 -delete 2>/dev/null || true
	fi
	mkdir -p "$REPO_ROOT/exam/course/$i"
done

setup_node_tools

# === QUESTION SEED RESOURCES (one block per question, appended below) ===

# --- Question 2: net-hardening seed workloads ---
# Setup creates no NetworkPolicy here, so every policy is an earlier answer.
"${KCTL[@]}" -n net-hardening delete networkpolicies --all
"${KCTL[@]}" -n net-hardening create deployment backend --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening expose deployment backend --port=80 --target-port=80 --name=backend-svc --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening create deployment frontend --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening rollout status deployment/backend --timeout=60s
"${KCTL[@]}" -n net-hardening rollout status deployment/frontend --timeout=60s

# --- Question 3: rbac-lab seed resources ---
# Setup creates no RBAC here, so every Role and RoleBinding is an earlier answer.
"${KCTL[@]}" -n rbac-lab delete rolebindings,roles --all
"${KCTL[@]}" -n rbac-lab create serviceaccount viewer-bot --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n rbac-lab create configmap app-config --from-literal=env=staging --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n rbac-lab create deployment sample-app --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -

# --- Question 4: kubelet on the worker node intentionally misconfigured ---
# This minikube profile's kubeadm-generated kubelet config ships with
# authentication.anonymous.enabled: false and no readOnlyPort (so the port is
# off), unlike a typical real-world/exam cluster. Deliberately turn on
# anonymous auth and the read-only port 10255 on the worker node, so the
# candidate has genuine hardening work to do. This also undoes an earlier
# attempt. Idempotent: only edits + restarts kubelet if something changed.
WORKER_NODE="${MINIKUBE_PROFILE}-m02"
# shellcheck disable=SC2016 # Expands on the node, not here.
Q4_MISCONFIGURE='
f=/var/lib/kubelet/config.yaml
changed=no
if ! sudo grep -A1 "anonymous:" "$f" | grep -q "enabled: true"; then
	sudo sed -i "/anonymous:/{n;s/enabled: false/enabled: true/}" "$f"
	changed=yes
fi
if ! sudo grep -qx "readOnlyPort: 10255" "$f"; then
	if sudo grep -q "^readOnlyPort:" "$f"; then
		sudo sed -i "s/^readOnlyPort:.*/readOnlyPort: 10255/" "$f"
	else
		printf "\nreadOnlyPort: 10255\n" | sudo tee -a "$f" >/dev/null
	fi
	changed=yes
fi
echo "CHANGED=$changed"
'
q4_result=$(minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- "$Q4_MISCONFIGURE" | tr -d '\r')
if ! grep -q "^CHANGED=" <<<"$q4_result"; then
	echo "Error: could not edit the kubelet config on $WORKER_NODE" >&2
	exit 1
fi
if grep -q "^CHANGED=yes" <<<"$q4_result"; then
	echo "  Question 4: enabling kubelet anonymous auth and read-only port on $WORKER_NODE (intentional misconfiguration)..."
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- "sudo systemctl restart kubelet"
	kubelet_status=""
	for i in $(seq 1 15); do
		kubelet_status=$(minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- "systemctl is-active kubelet" 2>/dev/null | tr -d '\r') || true
		if [ "$kubelet_status" = "active" ]; then
			break
		fi
		sleep 2
	done
	if [ "$kubelet_status" != "active" ]; then
		echo "  WARNING: kubelet on $WORKER_NODE did not become active after restart" >&2
	fi
else
	echo "  Question 4: kubelet on $WORKER_NODE already misconfigured, skipping."
fi

# --- Question 5: seccomp profile installed on every node ---
"${KCTL[@]}" -n workload-security delete pod seccomp-demo --ignore-not-found
SECCOMP_PROFILE="$EXAM_DIR/manifests/setup/deny-chmod.json"
for node in "$MINIKUBE_PROFILE" "${MINIKUBE_PROFILE}-m02"; do
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "sudo mkdir -p /var/lib/kubelet/seccomp/profiles"
	minikube cp -p "$MINIKUBE_PROFILE" "$SECCOMP_PROFILE" "${node}:/var/lib/kubelet/seccomp/profiles/deny-chmod.json"
done

# --- Questions 1, 6 and 10: kube-apiserver flags from an earlier attempt ---
# Setup does not undo kube-apiserver changes: with etcd encryption on, a
# plain manifest restore makes the encrypted Secrets unreadable. It removes
# leftover files only when the manifest no longer uses them, and otherwise
# tells the user to recreate the cluster.
APISERVER_LEFTOVERS=$(minikube ssh -p "$MINIKUBE_PROFILE" -n "$MINIKUBE_PROFILE" -- \
	"sudo grep -oE -- '--(audit-policy-file|audit-log-path|profiling=false|encryption-provider-config)' /etc/kubernetes/manifests/kube-apiserver.yaml; echo GREP_OK" |
	tr -d '\r')
if ! grep -q GREP_OK <<<"$APISERVER_LEFTOVERS"; then
	echo "Error: could not read the kube-apiserver manifest on $MINIKUBE_PROFILE" >&2
	exit 1
fi
APISERVER_LEFTOVERS=$({ grep -v GREP_OK <<<"$APISERVER_LEFTOVERS" || true; } | sort -u | tr '\n' ' ')
if [ -z "$APISERVER_LEFTOVERS" ]; then
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$MINIKUBE_PROFILE" -- \
		"sudo rm -rf /etc/kubernetes/audit-policy.yaml /etc/kubernetes/enc"
fi

# --- Question 7: no hardened-app yet ---
# Foreground deletion waits until the Pods are gone too. A Pod that is still
# terminating counts as Running in the scoring.
"${KCTL[@]}" -n workload-security delete deployment hardened-app --ignore-not-found --cascade=foreground

# --- Question 8: psa-lab without Pod Security labels ---
"${KCTL[@]}" label namespace psa-lab \
	pod-security.kubernetes.io/enforce- pod-security.kubernetes.io/enforce-version- \
	pod-security.kubernetes.io/warn- pod-security.kubernetes.io/warn-version- \
	pod-security.kubernetes.io/audit- pod-security.kubernetes.io/audit-version-

# --- Question 9: no web-supply-chain yet ---
"${KCTL[@]}" -n supply-chain delete deployment web-supply-chain --ignore-not-found --cascade=foreground

# --- Question 11: no Falco yet ---
# Remove every Helm release in the monitoring namespace, then Falco workloads
# that were installed without Helm.
if command -v helm >/dev/null 2>&1; then
	for release in $(helm --kube-context "$MINIKUBE_PROFILE" -n monitoring list -q); do
		helm --kube-context "$MINIKUBE_PROFILE" -n monitoring uninstall "$release" --wait
	done
fi
"${KCTL[@]}" -n monitoring delete daemonsets,deployments -l app.kubernetes.io/name=falco --ignore-not-found --wait
# Other exams install their own Falco (exam 2 in namespace falco). Remove it,
# so this question starts without any Falco in the cluster.
remove_falco "$MINIKUBE_PROFILE"

# --- Question 12: sa-lab workload that uses the default ServiceAccount ---
# The token mount is decided when a Pod is created, so reset the
# ServiceAccounts first, then replace the Pods: a Pod from an earlier attempt
# can lack the token even when its template is unchanged.
"${KCTL[@]}" -n sa-lab patch serviceaccount default -p '{"automountServiceAccountToken":null}'
"${KCTL[@]}" -n sa-lab delete serviceaccount token-app-sa --ignore-not-found
restore_seed "$EXAM_DIR/manifests/setup/q12-sa-lab.yaml"
"${KCTL[@]}" -n sa-lab delete pods -l app=token-app --grace-period=1

# --- Question 13: over-privileged anonymous user and ci-bot ServiceAccount ---
# Both bindings are the intentional misconfiguration. Re-creating them on each
# setup restores the unsolved state.
"${KCTL[@]}" -n ci create serviceaccount ci-bot --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" create clusterrolebinding ci-bot-admin --clusterrole=cluster-admin \
	--serviceaccount=ci:ci-bot --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" create clusterrolebinding anonymous-view --clusterrole=view \
	--user=system:anonymous --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
# The ci namespace holds no seeded RBAC, so any Role or RoleBinding in it is
# an answer from an earlier attempt.
"${KCTL[@]}" -n ci delete rolebindings,roles --all

# --- Question 14: unneeded listener service on the worker node ---
# The binary is a renamed copy of socat, so `ss -ltnp` shows "cks-telemetry".
minikube cp -p "$MINIKUBE_PROFILE" "$EXAM_DIR/manifests/setup/q14-cks-telemetry.service" \
	"${WORKER_NODE}:/etc/systemd/system/cks-telemetry.service"
minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- \
	"sudo install -m 0755 /usr/bin/socat /usr/local/bin/cks-telemetry && sudo systemctl daemon-reload && sudo systemctl enable --now cks-telemetry.service"

# --- Question 15: Secret exposed as environment variables ---
restore_seed "$EXAM_DIR/manifests/setup/q15-secret-lab.yaml"

# --- Question 16: Dockerfile and manifest for static analysis ---
# Copy only missing files, so a setup without --reset keeps earlier answers,
# like the other answer files in exam/course/.
for f in Dockerfile deployment.yaml; do
	if [ ! -f "$REPO_ROOT/exam/course/16/$f" ]; then
		cp "$EXAM_DIR/templates/q16/$f" "$REPO_ROOT/exam/course/16/$f"
		mark_seeded "16/$f"
	fi
done

# --- Question 17: no admission policy for registry-lab yet ---
# Delete the binding first, so the policy is never bound to nothing.
"${KCTL[@]}" delete validatingadmissionpolicybinding allowed-registries-binding --ignore-not-found
"${KCTL[@]}" delete validatingadmissionpolicy allowed-registries --ignore-not-found

# --- Question 19: three workloads, one of them reads /etc/shadow ---
restore_seed "$EXAM_DIR/manifests/setup/q19-runtime-lab.yaml"

# --- Question 20: nginx with a writable root filesystem ---
restore_seed "$EXAM_DIR/manifests/setup/q20-immutable-lab.yaml"

# === END QUESTION SEED RESOURCES ===

echo "Setup complete."

if [ -n "$APISERVER_LEFTOVERS" ]; then
	echo
	echo "WARNING: kube-apiserver still has flags from an earlier attempt: $APISERVER_LEFTOVERS" >&2
	echo "Questions 1, 6 and 10 can score points without new work." >&2
	echo "For a clean cluster, run: ./cks-dojo.sh <n> recreate" >&2
fi
