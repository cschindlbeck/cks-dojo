#!/bin/bash
set -euo pipefail

EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$EXAM_DIR/exam.conf"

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

# === QUESTION SEED RESOURCES (one block per question, appended below) ===

# --- Question 2: net-hardening seed workloads ---
"${KCTL[@]}" -n net-hardening create deployment backend --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening expose deployment backend --port=80 --target-port=80 --name=backend-svc --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening create deployment frontend --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n net-hardening rollout status deployment/backend --timeout=60s
"${KCTL[@]}" -n net-hardening rollout status deployment/frontend --timeout=60s

# --- Question 3: rbac-lab seed resources ---
"${KCTL[@]}" -n rbac-lab create serviceaccount viewer-bot --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n rbac-lab create configmap app-config --from-literal=env=staging --dry-run=client -o yaml | "${KCTL[@]}" apply -f -
"${KCTL[@]}" -n rbac-lab create deployment sample-app --image=nginx:1.25-alpine --dry-run=client -o yaml | "${KCTL[@]}" apply -f -

# --- Question 4: kubelet-m02 anonymous auth intentionally misconfigured ---
# This minikube profile's kubeadm-generated kubelet config ships with
# authentication.anonymous.enabled: false out of the box, unlike a typical
# real-world/exam cluster where it defaults to enabled. Deliberately flip it
# to true on the worker node so the candidate has genuine hardening work to
# do. Idempotent: only edits + restarts kubelet if not already misconfigured
# this way.
WORKER_NODE="${MINIKUBE_PROFILE}-m02"
anon_enabled="false"
if minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- \
	"sudo grep -A1 'anonymous:' /var/lib/kubelet/config.yaml" 2>/dev/null | grep -q "enabled: true"; then
	anon_enabled="true"
fi
if [ "$anon_enabled" != "true" ]; then
	echo "  Question 4: enabling kubelet anonymous auth on $WORKER_NODE (intentional misconfiguration)..."
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- \
		"sudo sed -i '/anonymous:/{n;s/enabled: false/enabled: true/}' /var/lib/kubelet/config.yaml"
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
	echo "  Question 4: kubelet anonymous auth already enabled on $WORKER_NODE, skipping."
fi

# --- Question 5: seccomp profile installed on every node ---
SECCOMP_PROFILE="$EXAM_DIR/manifests/setup/deny-chmod.json"
for node in "$MINIKUBE_PROFILE" "${MINIKUBE_PROFILE}-m02"; do
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "sudo mkdir -p /var/lib/kubelet/seccomp/profiles"
	minikube cp -p "$MINIKUBE_PROFILE" "$SECCOMP_PROFILE" "${node}:/var/lib/kubelet/seccomp/profiles/deny-chmod.json"
done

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
