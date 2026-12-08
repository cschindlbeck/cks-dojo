#!/bin/bash
# scoring-functions.sh - one score_qN() per question. Each sets a global
# QN_SCORE and prints per-criterion pass/fail via common.sh helpers.

# QN_SCORE globals are read by run-scoring.sh, which sources this file.
# shellcheck disable=SC2034
EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$REPO_ROOT/scripts/lib/common.sh"
source "$EXAM_DIR/exam.conf"

KCTL=(kubectl --context "$MINIKUBE_PROFILE")
LOCAL_EXAM_DIR="$REPO_ROOT/exam/course"
WORKER_NODE="${MINIKUBE_PROFILE}-m02"

# Runs a shell snippet on a node and prints its output without CR characters.
# Falls back to docker exec when minikube ssh does not work (docker driver).
node_run() {
	local node="$1" snippet="$2"
	if minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- true >/dev/null 2>&1; then
		minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "$snippet" 2>/dev/null | tr -d '\r'
	elif [ "$(minikube profile list -o json 2>/dev/null | jq -r --arg p "$MINIKUBE_PROFILE" '.valid[] | select(.Name==$p) | .Config.Driver')" = "docker" ]; then
		docker exec "$node" bash -c "$snippet" 2>/dev/null | tr -d '\r'
	else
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

# Prints "true" if the condition command succeeds, else "false".
ok() {
	if "$@" >/dev/null 2>&1; then echo true; else echo false; fi
}

# Prints the answer of `kubectl auth can-i` for a subject ("yes" or "no").
can_i() {
	local as="$1"
	shift
	"${KCTL[@]}" auth can-i "$@" --as="$as" 2>/dev/null
}

# Prints a file without CR, LF and blanks, for one-word answers.
read_word() {
	{ tr -d '\r\n[:space:]' <"$1"; } 2>/dev/null
}

# Prints the non-empty lines of a file, without CR and blanks, sorted.
read_lines() {
	{ tr -d '\r[:blank:]' <"$1"; } 2>/dev/null | grep -v '^$' | sort -u
}

# Runs a short-lived Pod and prints its output. The Pod is always removed.
run_probe() {
	local ns="$1" name="$2" labels="$3" cmd="$4"
	"${KCTL[@]}" -n "$ns" delete pod "$name" --ignore-not-found --grace-period=0 --force >/dev/null 2>&1
	# A sleeping Pod plus exec: `run --rm -i` loses the output of a command
	# that ends before kubectl attaches.
	"${KCTL[@]}" -n "$ns" run "$name" --restart=Never --image=busybox:1.36 --labels="$labels" \
		--command -- sleep 300 >/dev/null 2>&1 &&
		"${KCTL[@]}" -n "$ns" wait --for=condition=Ready "pod/$name" --timeout=90s >/dev/null 2>&1 &&
		"${KCTL[@]}" -n "$ns" exec "$name" -- sh -c "$cmd" 2>/dev/null
	"${KCTL[@]}" -n "$ns" delete pod "$name" --ignore-not-found --grace-period=0 --force >/dev/null 2>&1
}

# Name of the newest Running Pod with the label app=<name>.
running_pod() {
	"${KCTL[@]}" -n "$1" get pods -l app="$2" --field-selector=status.phase=Running \
		--sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null
}

# === SCORING FUNCTIONS (one score_qN per question, appended below) ===

# === END SCORING FUNCTIONS ===
