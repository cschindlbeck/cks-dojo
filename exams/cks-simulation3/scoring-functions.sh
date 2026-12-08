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
CP_NODE="$MINIKUBE_PROFILE"
WORKER_NODE="${MINIKUBE_PROFILE}-m02"

# Runs a shell snippet on a node and prints its output without CR characters.
# Falls back to docker exec when minikube ssh does not work (docker driver).
node_run() {
	local node="$1" snippet="$2"
	if minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- true </dev/null >/dev/null 2>&1; then
		minikube ssh -p "$MINIKUBE_PROFILE" -n "$node" -- "$snippet" </dev/null 2>/dev/null | tr -d '\r'
	elif [ "$(minikube profile list -o json 2>/dev/null | jq -r --arg p "$MINIKUBE_PROFILE" '.valid[] | select(.Name==$p) | .Config.Driver')" = "docker" ]; then
		docker exec "$node" bash -c "$snippet" </dev/null 2>/dev/null | tr -d '\r'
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

# Prints "true" if the probe output holds the marker, else "false".
probe_says() {
	grep -q "$1" <<<"$2" && echo true || echo false
}

score_q1() {
	print_header "Question 1 | Tenant Isolation with NetworkPolicies (9 points)"
	local score=0
	local reach='&& echo REACHED || echo BLOCKED'
	local out api_ip web_ip
	local denied=false
	api_ip=$("${KCTL[@]}" -n tenant-a get svc api-svc -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
	web_ip=$("${KCTL[@]}" -n tenant-b get svc web-svc -o jsonpath='{.spec.clusterIP}' 2>/dev/null)

	out=$(run_probe tenant-b q1-probe-b "app=q1-probe" "wget -q -T 4 -O /dev/null http://$api_ip $reach")
	if check_criterion "A Pod in tenant-b cannot reach api-svc.tenant-a" "$(probe_says BLOCKED "$out")"; then
		((score += 2))
		denied=true
	fi

	out=$(run_probe observability q1-probe-obs "app=q1-probe" "wget -q -T 4 -O /dev/null http://$api_ip $reach")
	if check_criterion "A Pod in observability without app=prometheus cannot reach api-svc.tenant-a" "$(probe_says BLOCKED "$out")"; then
		((score += 1))
		denied=true
	fi

	out=$(run_probe tenant-a q1-probe-a "app=q1-probe" "wget -q -T 4 -O /dev/null http://$web_ip $reach")
	if check_criterion "A Pod in tenant-a cannot reach web-svc.tenant-b" "$(probe_says BLOCKED "$out")"; then
		((score += 1))
		denied=true
	fi

	out=$(run_probe tenant-a q1-probe-a "app=q1-probe" "wget -q -T 6 -O /dev/null http://api-svc $reach")
	if check_criterion "A Pod in tenant-a reaches api-svc by name (DNS and same namespace)" "$(probe_says REACHED "$out")" && [ "$denied" = "true" ]; then
		((score += 2))
	fi

	out=$(run_probe observability q1-probe-prom "app=prometheus" "wget -q -T 6 -O /dev/null http://api-svc.tenant-a $reach")
	if check_criterion "A Pod in observability with app=prometheus reaches api-svc.tenant-a" "$(probe_says REACHED "$out")" && [ "$denied" = "true" ]; then
		((score += 2))
	fi

	local saved="false"
	grep -q "tenant-isolation" "$LOCAL_EXAM_DIR/1/netpol.yaml" 2>/dev/null && saved="true"
	check_criterion "tenant-isolation saved to exam/course/1/netpol.yaml" "$saved" && ((score += 1))

	Q1_SCORE=$score
	echo "  Question 1 score: $score / 9"
}

score_q2() {
	print_header "Question 2 | CIS Benchmark for Controller Manager and Scheduler (7 points)"
	local score=0
	local procs
	procs=$(node_run "$CP_NODE" "ps -eo args")

	local cm_ok="false" sched_ok="false"
	grep -E '^[^ ]*kube-controller-manager ' <<<"$procs" | grep -q -- '--profiling=false' && cm_ok="true"
	check_criterion "kube-controller-manager runs with --profiling=false" "$cm_ok" && ((score += 2))
	grep -E '^[^ ]*kube-scheduler ' <<<"$procs" | grep -q -- '--profiling=false' && sched_ok="true"
	check_criterion "kube-scheduler runs with --profiling=false" "$sched_ok" && ((score += 2))

	local ready="false" c
	if [ "$cm_ok" = "true" ] && [ "$sched_ok" = "true" ]; then
		ready="true"
		for c in kube-controller-manager kube-scheduler; do
			"${KCTL[@]}" -n kube-system get pod "$c-$CP_NODE" -o json 2>/dev/null |
				jq -e '.status.conditions // [] | any(.type == "Ready" and .status == "True")' >/dev/null 2>&1 || ready="false"
		done
	fi
	check_criterion "Both kube-controller-manager and kube-scheduler Pods are Ready" "$ready" && ((score += 1))

	local report="$LOCAL_EXAM_DIR/2/kube-bench.txt" sections="false"
	if [ -s "$report" ]; then
		local text
		text=$(tr -d '\r' <"$report")
		grep -qE '^\[[A-Z]+\] 1\.3 Controller Manager' <<<"$text" &&
			grep -qE '^\[[A-Z]+\] 1\.3\.2 .*profiling' <<<"$text" &&
			grep -qE '^\[[A-Z]+\] 1\.4 Scheduler' <<<"$text" &&
			grep -qE '^\[[A-Z]+\] 1\.4\.1 .*profiling' <<<"$text" && sections="true"
	fi
	check_criterion "kube-bench.txt holds the controller manager and scheduler sections" "$sections" && ((score += 2))

	Q2_SCORE=$score
	echo "  Question 2 score: $score / 7"
}

# Prints the JSON payload of a JWT file.
jwt_claims() {
	local p
	[ -r "$1" ] || return 1
	p=$(cut -d. -f2 <"$1" 2>/dev/null | tr -d '\r\n[:space:]' | tr '_-' '/+')
	[ -n "$p" ] || return 1
	while [ $((${#p} % 4)) -ne 0 ]; do p+="="; done
	printf '%s' "$p" | base64 -d 2>/dev/null
}

# Prints the cluster CA certificate of the exam kubeconfig.
cluster_ca() {
	local cfg data path
	if [ -f "$REPO_ROOT/exam/.session/kubeconfig" ]; then
		cfg=$(kubectl --kubeconfig "$REPO_ROOT/exam/.session/kubeconfig" config view --raw --minify -o json 2>/dev/null)
	else
		cfg=$("${KCTL[@]}" config view --raw --minify -o json 2>/dev/null)
	fi
	data=$(jq -r '.clusters[0].cluster["certificate-authority-data"] // empty' <<<"$cfg")
	if [ -n "$data" ]; then
		printf '%s' "$data" | base64 -d
		return
	fi
	path=$(jq -r '.clusters[0].cluster["certificate-authority"] // empty' <<<"$cfg")
	[ -n "$path" ] && cat "$path"
}

score_q3() {
	print_header "Question 3 | Access the API Server with curl (7 points)"
	local score=0
	local dir="$LOCAL_EXAM_DIR/3"

	local claims issuer id_ok="false" ttl_ok="false"
	claims=$(jwt_claims "$dir/token")
	issuer=$("${KCTL[@]}" get --raw /.well-known/openid-configuration 2>/dev/null | jq -r .issuer 2>/dev/null)
	if [ -n "$issuer" ] && jq -e --arg iss "$issuer" '.sub == "system:serviceaccount:api-lab:inventory" and .iss == $iss' <<<"$claims" >/dev/null 2>&1; then
		id_ok="true"
	fi
	check_criterion "token is for system:serviceaccount:api-lab:inventory from the cluster issuer" "$id_ok" && ((score += 2))
	jq -e '(.exp - .iat) >= 3590 and (.exp - .iat) <= 3610' <<<"$claims" >/dev/null 2>&1 && ttl_ok="true"
	check_criterion "token is valid for 1 hour" "$ttl_ok" && ((score += 1))

	local ca_ok="false" want got
	if [ -s "$dir/ca.crt" ]; then
		want=$(cluster_ca | openssl x509 -noout -fingerprint -sha256 2>/dev/null)
		got=$(tr -d '\r' <"$dir/ca.crt" | openssl x509 -noout -fingerprint -sha256 2>/dev/null)
		[ -n "$want" ] && [ "$want" = "$got" ] && ca_ok="true"
	fi
	check_criterion "ca.crt is the cluster CA certificate" "$ca_ok" && ((score += 1))

	local live pods_ok="false"
	live=$("${KCTL[@]}" -n api-lab get pods -l app=inventory-app -o json 2>/dev/null | jq -c '[.items[].metadata.name] | sort')
	if jq -e --argjson live "${live:-[]}" '.kind == "PodList"
		and (.items | length) == 2
		and (([.items[].metadata.name] | sort) == $live
			or all(.items[]; .metadata.labels.app == "inventory-app" and .metadata.namespace == "api-lab"))' \
		"$dir/pods.json" >/dev/null 2>&1; then
		pods_ok="true"
	fi
	check_criterion "pods.json is a PodList with the 2 inventory-app Pods" "$pods_ok" && ((score += 2))

	local curl_ok="false" sh="$dir/curl.sh"
	if [ -s "$sh" ] && grep -q -- '--cacert' "$sh" && grep -qi 'Bearer' "$sh" &&
		! grep -qE -- '(^|[[:space:]])(-k|--insecure)([[:space:]]|$)|(^|[[:space:]])-[A-Za-z]*k[A-Za-z]*([[:space:]]|$)' "$sh"; then
		curl_ok="true"
	fi
	check_criterion "curl.sh uses --cacert and a Bearer header, without -k or --insecure" "$curl_ok" && ((score += 1))

	Q3_SCORE=$score
	echo "  Question 3 score: $score / 7"
}

# === END SCORING FUNCTIONS ===
