#!/bin/bash
# Output and check helpers for the scoring of every exam.
#
# ui/internal/scoring parses this output: a header line
# "Question N | Title (P points)", one "[PASS] text" or "[FAIL] text" line per
# criterion, and "Question N score: S / P". Colors are ANSI codes that the
# parser strips.

_CKS_COLOR_HEADER=$'\033[1;33m'
_CKS_COLOR_PASS=$'\033[0;32m'
_CKS_COLOR_FAIL=$'\033[0;31m'
_CKS_COLOR_OFF=$'\033[0m'

print_header() { printf '\n%s%s%s\n' "$_CKS_COLOR_HEADER" "$1" "$_CKS_COLOR_OFF"; }
print_success() { printf '  %s[PASS]%s %s\n' "$_CKS_COLOR_PASS" "$_CKS_COLOR_OFF" "$1"; }
print_fail() { printf '  %s[FAIL]%s %s\n' "$_CKS_COLOR_FAIL" "$_CKS_COLOR_OFF" "$1"; }

# check_criterion TEXT RESULT prints TEXT as a pass when RESULT is "true", else
# as a fail. It returns 1 for a fail, so a caller can add points with &&.
check_criterion() {
	if [ "$2" = true ]; then
		print_success "$1"
		return 0
	fi
	print_fail "$1"
	return 1
}

# A Pod in CrashLoopBackOff keeps the phase Running, so the checks below use
# the Ready condition. They print "true" or "false" and need KCTL.

# pod_ready NS POD: the Pod is Ready.
pod_ready() {
	[ "$("${KCTL[@]}" -n "$1" get pod "$2" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = "True" ] &&
		echo true || echo false
}

# pods_ready NS SELECTOR: at least one Pod matches, and all matching Pods are Ready.
pods_ready() {
	local states
	states=$("${KCTL[@]}" -n "$1" get pods -l "$2" -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null)
	[ -n "$states" ] && ! grep -qvx True <<<"$states" && echo true || echo false
}

# deploy_rolled_out NS DEPLOY: the same test as `kubectl rollout status`. All
# replicas run the current Pod template and are available, and no old Pod is
# left. availableReplicas alone also counts the old Pods of a stuck rollout.
deploy_rolled_out() {
	local gen observed desired updated available total
	IFS='|' read -r gen observed desired updated available total < <("${KCTL[@]}" -n "$1" get deploy "$2" \
		-o jsonpath='{.metadata.generation}|{.status.observedGeneration}|{.spec.replicas}|{.status.updatedReplicas}|{.status.availableReplicas}|{.status.replicas}{"\n"}' 2>/dev/null)
	[ -n "$desired" ] && [ "$desired" -gt 0 ] && [ "${observed:-0}" -ge "${gen:-1}" ] &&
		[ "${updated:-0}" = "$desired" ] && [ "${available:-0}" = "$desired" ] && [ "${total:-0}" = "$desired" ] &&
		echo true || echo false
}

# apiserver_container_id prints the ID of the running kube-apiserver container,
# or nothing when the API server does not answer. A new ID means a restart.
apiserver_container_id() {
	"${KCTL[@]}" -n kube-system get pods -l component=kube-apiserver \
		-o jsonpath='{.items[0].status.containerStatuses[0].containerID}' 2>/dev/null
}
