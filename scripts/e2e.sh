#!/bin/bash
# End-to-end check of one exam on the local cks-dojo cluster: setup, scoring
# of the unsolved exam, and a start of the exam UI server. CI runs it on Linux.
#
# Usage: scripts/e2e.sh <exam-number> [--keep-cluster]
#
# Without --keep-cluster it recreates the minikube profile. It always deletes
# the answer files in exam/course/ and discards the exam session.
# Logs go to $E2E_LOG_DIR (default: a new temp dir).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NUM="${1:?usage: $0 <exam-number> [--keep-cluster]}"
KEEP_CLUSTER=false
[ "${2:-}" = "--keep-cluster" ] && KEEP_CLUSTER=true
EXAM_DIR="$REPO_ROOT/exams/cks-simulation$NUM"
if [ ! -d "$EXAM_DIR" ]; then
	echo "Error: no exam found for number '$NUM'" >&2
	exit 1
fi
source "$EXAM_DIR/exam.conf"

LOG_DIR="${E2E_LOG_DIR:-$(mktemp -d)}"
mkdir -p "$LOG_DIR"
echo "Logs: $LOG_DIR"

FAILED=0
fail() {
	echo "E2E FAIL: $1" >&2
	FAILED=1
}

ESC=$(printf '\033')
plain() { sed "s/${ESC}\[[0-9;]*m//g" "$1"; }

# Errors of host tools that differ between macOS (BSD) and Linux (GNU).
PORTABILITY_ERRORS='command not found|syntax error|illegal option|invalid option|unrecognized option|stray \\|^(awk|sed|tr|cut|base64|grep|find|sort|head|stat|date|mktemp|xargs):'

check_portability() {
	local hits
	hits=$(plain "$1" | grep -E "$PORTABILITY_ERRORS" || true)
	[ -z "$hits" ] || fail "$2 printed tool errors:"$'\n'"$hits"
}

echo "=== Setup of exam $NUM"
if [ "$KEEP_CLUSTER" = true ]; then
	set -- setup --reset
else
	set -- recreate --yes
fi
if ! "$REPO_ROOT/cks-dojo.sh" "$NUM" "$@" 2>&1 | tee "$LOG_DIR/setup.log"; then
	fail "setup exited with an error"
fi
check_portability "$LOG_DIR/setup.log" "setup"

echo "=== Scoring of the unsolved exam $NUM"
if ! "$REPO_ROOT/cks-dojo.sh" "$NUM" score 2>&1 | tee "$LOG_DIR/score.log"; then
	fail "scoring exited with an error"
fi
check_portability "$LOG_DIR/score.log" "scoring"
total=$(plain "$LOG_DIR/score.log" | grep -E '^TOTAL: [0-9]+ / [0-9]+ -- (PASS|FAIL)' || true)
case "$total" in
*"-- FAIL"*) ;;
"") fail "scoring printed no TOTAL line" ;;
*) fail "the unsolved exam did not fail: $total" ;;
esac
headers=$(plain "$LOG_DIR/score.log" | grep -cE '^Question [0-9]+ \|' || true)
[ "$headers" -eq "$TOTAL_QUESTIONS" ] ||
	fail "scoring printed $headers question headers, want $TOTAL_QUESTIONS"
if grep -q '^SCORING WARNING' "$LOG_DIR/score.log"; then
	fail "the kube-apiserver restarted or did not answer during scoring"
fi

echo "=== Exam UI server of exam $NUM"
ui_log="$LOG_DIR/ui.log"
"$REPO_ROOT/cks-dojo.sh" "$NUM" exam --new --no-open >"$ui_log" 2>&1 &
ui_pid=$!
url=""
# The first start builds bin/cks-dojo-ui, which can take a while.
for _ in $(seq 1 180); do
	url=$(sed -n 's/^ *URL: *//p' "$ui_log" | head -n 1)
	[ -n "$url" ] && break
	kill -0 "$ui_pid" 2>/dev/null || break
	sleep 1
done
if [ -z "$url" ]; then
	fail "the exam UI server printed no URL"
else
	jar="$LOG_DIR/cookies.txt"
	code=$(curl -sS -o /dev/null -w '%{http_code}' -c "$jar" -b "$jar" -L "$url" || true)
	[ "$code" = 200 ] || fail "GET of the exam URL returned HTTP $code, want 200"
	base="${url%%/\?*}"
	n=$(curl -sS -b "$jar" "$base/api/exam" | jq '.questions | length' || true)
	[ "$n" = "$TOTAL_QUESTIONS" ] || fail "/api/exam has $n questions, want $TOTAL_QUESTIONS"
	state=$("$REPO_ROOT/bin/cks-dojo-ui" status --repo-root "$REPO_ROOT" || true)
	case "$state" in
	"locked $ui_pid") ;;
	*) fail "status while the server runs is '$state', want 'locked $ui_pid'" ;;
	esac
fi
kill -TERM "$ui_pid" 2>/dev/null || true
wait "$ui_pid" || true
cat "$ui_log"
grep -q '^Session stopped\.' "$ui_log" || fail "the exam UI server did not stop cleanly"
if grep -qE 'bash-completion v2 not found|bash is older than 4\.1' "$ui_log"; then
	fail "the exam shell has no kubectl completion"
fi

# Prints the cluster state that explains a failed setup: nodes, all Pods, and
# describe and logs of each Pod that is not ready.
diagnose() {
	local k=(kubectl --context "$MINIKUBE_PROFILE") ns name
	echo "=== Diagnostics"
	echo "Host kernel: $(uname -sr)"
	if [ "$(uname -s)" = Linux ]; then
		sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches || true
	fi
	"${k[@]}" get nodes -o wide || true
	"${k[@]}" describe nodes | grep -A 12 '^Allocated resources' || true
	"${k[@]}" get pods -A -o wide || true
	"${k[@]}" get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace} {.metadata.name} {.status.phase} {.status.containerStatuses[*].ready}{"\n"}{end}' |
		awk '$3 != "Succeeded" && ($3 != "Running" || / false/) { print $1, $2 }' |
		while read -r ns name; do
			echo "--- Pod $ns/$name"
			"${k[@]}" -n "$ns" describe pod "$name" | sed -n '/^Events:/,$p' || true
			"${k[@]}" -n "$ns" logs "$name" --all-containers --prefix --tail=40 || true
			"${k[@]}" -n "$ns" logs "$name" --all-containers --prefix --tail=40 --previous 2>/dev/null || true
		done
}

if [ "$FAILED" -ne 0 ]; then
	diagnose 2>&1 | tee "$LOG_DIR/diagnostics.log"
	echo "=== E2E of exam $NUM FAILED. Logs: $LOG_DIR" >&2
	exit 1
fi
echo "=== E2E of exam $NUM passed"
