#!/bin/bash
# Shared print/scoring helpers for cks-dojo exams.

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_header() { echo -e "\n${YELLOW}$1${NC}"; }
print_success() { echo -e "  ${GREEN}[PASS]${NC} $1"; }
print_fail() { echo -e "  ${RED}[FAIL]${NC} $1"; }

# check_criterion "description" "true"|"false"
# Prints pass/fail and returns 0 (pass) or 1 (fail), so callers can do:
#   check_criterion "..." "$cond" && ((score+=N))
check_criterion() {
	local description="$1"
	local condition="$2"

	if [ "$condition" = "true" ]; then
		print_success "$description"
		return 0
	else
		print_fail "$description"
		return 1
	fi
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
