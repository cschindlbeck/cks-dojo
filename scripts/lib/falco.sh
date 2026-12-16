#!/bin/bash
# Falco helpers for the setup scripts. All exams share one cluster, and each
# exam expects its own Falco state, so a setup removes the Falco of the other
# exams. Needs kubectl and jq. Without helm, only DaemonSets are deleted.

# remove_falco <kube-context> [<namespace to keep>]
# Uninstalls every Helm release of the falco chart and deletes every other
# Falco DaemonSet, except in the namespace to keep.
remove_falco() {
	local ctx="$1" keep="${2:-}" ns name list
	# The lists are read first, so that a failing helm or kubectl call stops a
	# setup that runs with set -e.
	if command -v helm >/dev/null 2>&1; then
		list=$(helm --kube-context "$ctx" list -A --deployed --failed --pending -o json)
		list=$(jq -r '.[] | select(.chart | test("^falco-[0-9]")) | "\(.namespace) \(.name)"' <<<"$list")
		while read -r ns name; do
			[ -n "$name" ] || continue
			[ "$ns" != "$keep" ] || continue
			echo "  Removing Falco release '$name' in namespace '$ns'..."
			helm --kube-context "$ctx" -n "$ns" uninstall "$name" --wait
		done <<<"$list"
	fi
	list=$(kubectl --context "$ctx" get daemonsets -A -l app.kubernetes.io/name=falco \
		-o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}')
	while read -r ns name; do
		[ -n "$name" ] || continue
		[ "$ns" != "$keep" ] || continue
		echo "  Removing Falco DaemonSet '$name' in namespace '$ns'..."
		kubectl --context "$ctx" -n "$ns" delete daemonset "$name" --wait
	done <<<"$list"
}
