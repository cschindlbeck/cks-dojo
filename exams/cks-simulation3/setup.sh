#!/bin/bash
# SEED, CP_NODE and WORKER_NODE are used by the question blocks added later.
# shellcheck disable=SC2034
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
	if minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- true >/dev/null 2>&1; then
		minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "$snippet" | tr -d '\r'
	elif [ "$(minikube profile list -o json 2>/dev/null | jq -r --arg p "$MINIKUBE_PROFILE" '.valid[] | select(.Name==$p) | .Config.Driver')" = "docker" ]; then
		docker exec "$node" bash -c "$snippet" | tr -d '\r'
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

# === END QUESTION SEED RESOURCES ===

# Wait for the seeded workloads, so the exam starts with running Pods.
for ref in "${WAIT_DEPLOYS[@]+"${WAIT_DEPLOYS[@]}"}"; do
	"${KCTL[@]}" -n "${ref%%/*}" rollout status "deployment/${ref#*/}" --timeout=300s
done

echo "Setup complete."
