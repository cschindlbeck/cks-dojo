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

	out=""
	[ -n "$api_ip" ] && out=$(run_probe tenant-b q1-probe-b "app=q1-probe" "wget -q -T 4 -O /dev/null http://$api_ip $reach")
	if check_criterion "A Pod in tenant-b cannot reach api-svc.tenant-a" "$(probe_says BLOCKED "$out")"; then
		((score += 2))
		denied=true
	fi

	out=""
	[ -n "$api_ip" ] && out=$(run_probe observability q1-probe-obs "app=q1-probe" "wget -q -T 4 -O /dev/null http://$api_ip $reach")
	if check_criterion "A Pod in observability without app=prometheus cannot reach api-svc.tenant-a" "$(probe_says BLOCKED "$out")"; then
		((score += 1))
		denied=true
	fi

	out=""
	[ -n "$web_ip" ] && out=$(run_probe tenant-a q1-probe-a "app=q1-probe" "wget -q -T 4 -O /dev/null http://$web_ip $reach")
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
	procs=$(node_run "$CP_NODE" "ps -eww -o args")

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

score_q4() {
	print_header "Question 4 | Bootstrap Token for Worker Nodes (7 points)"
	local score=0
	local token="dojo42.8a5f1c3e9b7d2f40" group="system:bootstrappers:cks-workers"
	local sec
	sec=$("${KCTL[@]}" -n kube-system get secret bootstrap-token-dojo42 -o json 2>/dev/null)

	local fields_ok="false"
	jq -e '.type == "bootstrap.kubernetes.io/token"
		and (.data["token-id"] | @base64d) == "dojo42"
		and (.data["token-secret"] | @base64d) == "8a5f1c3e9b7d2f40"
		and ((.data["usage-bootstrap-authentication"] // "" | @base64d) == "true")
		and ((.data["usage-bootstrap-signing"] // "" | @base64d) != "true")' <<<"$sec" >/dev/null 2>&1 && fields_ok="true"
	check_criterion "Secret bootstrap-token-dojo42 has the right type and fields, signing is off" "$fields_ok" && ((score += 2))

	local exp_ok="false"
	jq -e --arg g "$group" '((.data["auth-extra-groups"] // "" | @base64d) | split(",") | index($g)) != null
		and ((.data.expiration // "" | @base64d | fromdateiso8601) as $e
			| (.metadata.creationTimestamp | fromdateiso8601) as $c
			| $e > $c and $e <= $c + 86400 + 60)' <<<"$sec" >/dev/null 2>&1 && exp_ok="true"
	check_criterion "Token has the extra group $group and expires within 24 hours of creation" "$exp_ok" && ((score += 1))

	local who="false" server ca_file out
	server=$("${KCTL[@]}" config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null)
	ca_file=$(mktemp)
	cluster_ca >"$ca_file"
	out=$(KUBECONFIG=/dev/null kubectl --server="$server" --certificate-authority="$ca_file" --token="$token" auth whoami -o json 2>/dev/null)
	rm -f "$ca_file"
	jq -e --arg g "$group" '.status.userInfo.username == "system:bootstrap:dojo42"
		and (.status.userInfo.groups | index($g)) != null' <<<"$out" >/dev/null 2>&1 && who="true"
	# The API server caches a valid token for a short time after its Secret is deleted.
	check_criterion "The token authenticates as system:bootstrap:dojo42 with the extra group" "$who" &&
		[ "$fields_ok" = "true" ] && ((score += 2))

	local rbac_ok="false"
	if [ "$("${KCTL[@]}" get clusterrolebinding cks-workers-node-bootstrapper -o json 2>/dev/null |
		jq -r --arg g "$group" 'select(.roleRef.kind == "ClusterRole" and .roleRef.name == "system:node-bootstrapper"
			and any(.subjects[]?; .kind == "Group" and .name == $g)) | "ok"')" = "ok" ] &&
		[ "$(can_i system:bootstrap:dojo42 create certificatesigningrequests --as-group="$group")" = "yes" ] &&
		[ "$(can_i system:bootstrap:dojo42 list secrets -A --as-group="$group")" = "no" ]; then
		rbac_ok="true"
	fi
	check_criterion "The group can create CSRs through cks-workers-node-bootstrapper but cannot list Secrets" "$rbac_ok" && ((score += 2))

	Q4_SCORE=$score
	echo "  Question 4 score: $score / 7"
}

score_q5() {
	print_header "Question 5 | Scope ClusterRoles with RoleBindings (8 points)"
	local score=0
	local v
	sre() {
		local verb="$1"
		shift
		can_i alex "$verb" "$@" --as-group=sre
	}

	local edit_gone="false"
	"${KCTL[@]}" get clusterrolebinding sre-edit >/dev/null 2>&1 || edit_gone="true"
	local no_default="false"
	[ "$(sre create deployments.apps -n default)" = "no" ] && no_default="true"
	check_criterion "sre-edit is deleted and sre cannot create Deployments in default" \
		"$([ "$edit_gone" = "true" ] && [ "$no_default" = "true" ] && echo true || echo false)" && ((score += 2))

	local view="true" ns
	for ns in sre-prod sre-staging; do
		[ "$(sre get pods -n "$ns")" = "yes" ] || view="false"
		[ "$(sre list deployments.apps -n "$ns")" = "yes" ] || view="false"
	done
	check_criterion "sre can view in sre-prod and sre-staging" \
		"$([ "$view" = "true" ] && [ "$edit_gone" = "true" ] && echo true || echo false)" && ((score += 2))

	local edit_ok="true"
	for v in create update delete; do
		[ "$(sre "$v" deployments.apps -n sre-staging)" = "yes" ] || edit_ok="false"
	done
	for v in create update delete; do
		[ "$(sre "$v" deployments.apps -n sre-prod)" = "no" ] || edit_ok="false"
	done
	check_criterion "sre can edit in sre-staging and cannot edit in sre-prod" "$edit_ok" && ((score += 2))

	local nodes="true"
	for v in get list watch; do
		[ "$(sre "$v" nodes)" = "yes" ] || nodes="false"
	done
	[ "$(sre delete nodes)" = "no" ] || nodes="false"
	check_criterion "sre can get, list and watch nodes but cannot delete them" "$nodes" && ((score += 2))

	Q5_SCORE=$score
	echo "  Question 5 score: $score / 8"
}

score_q6() {
	print_header "Question 6 | Remove Impersonation and Wildcards (7 points)"
	local score=0
	local sa="system:serviceaccount:platform:ops-bot"
	local v r

	local keeps="true"
	for v in get list watch create update patch delete; do
		for r in deployments.apps statefulsets.apps daemonsets.apps; do
			[ "$(can_i "$sa" "$v" "$r" -n platform)" = "yes" ] || keeps="false"
		done
	done
	for v in get list watch; do
		[ "$(can_i "$sa" "$v" pods -n platform)" = "yes" ] || keeps="false"
		[ "$(can_i "$sa" "$v" pods --subresource=log -n platform)" = "yes" ] || keeps="false"
	done

	local no_imp="true"
	for r in users groups serviceaccounts; do
		[ "$(can_i "$sa" impersonate "$r")" = "no" ] || no_imp="false"
	done
	local no_rbac="true"
	for v in create update patch delete bind escalate; do
		[ "$(can_i "$sa" "$v" clusterrolebindings.rbac.authorization.k8s.io)" = "no" ] || no_rbac="false"
		[ "$(can_i "$sa" "$v" roles.rbac.authorization.k8s.io -n platform)" = "no" ] || no_rbac="false"
	done
	local no_wild="false"
	"${KCTL[@]}" get clusterrole platform-ops -o json 2>/dev/null |
		jq -e '[.rules[] | (.apiGroups // [])[], (.resources // [])[], (.verbs // [])[]] | all(. != "*")' >/dev/null 2>&1 && no_wild="true"
	local fixed="false"
	[ "$no_imp" = "true" ] && [ "$no_rbac" = "true" ] && [ "$no_wild" = "true" ] && fixed="true"

	check_criterion "ops-bot keeps its rights on workloads and Pods" "$keeps" && [ "$fixed" = "true" ] && ((score += 2))
	check_criterion "ops-bot cannot impersonate users, groups or ServiceAccounts" "$no_imp" && [ "$keeps" = "true" ] && ((score += 2))
	check_criterion "ops-bot cannot change ClusterRoleBindings or Roles" "$no_rbac" && [ "$keeps" = "true" ] && ((score += 1))
	check_criterion "platform-ops has no * in apiGroups, resources or verbs" "$no_wild" && [ "$keeps" = "true" ] && ((score += 1))

	local same="false" subj
	subj=$({
		"${KCTL[@]}" get clusterrolebindings -o json
		"${KCTL[@]}" get rolebindings -A -o json
	} 2>/dev/null | jq -s -c '[.[].items[] | select(any(.subjects[]?; .kind == "ServiceAccount" and .name == "ops-bot"))
		| [.kind, .metadata.name, .roleRef.kind, .roleRef.name]]')
	[ "$subj" = '[["ClusterRoleBinding","platform-ops","ClusterRole","platform-ops"]]' ] && same="true"
	check_criterion "CRB platform-ops is unchanged and no other binding grants rights to ops-bot" "$same" &&
		[ "$keeps" = "true" ] && [ "$fixed" = "true" ] && ((score += 1))

	Q6_SCORE=$score
	echo "  Question 6 score: $score / 7"
}

score_q7() {
	print_header "Question 7 | SSH Hardening (8 points)"
	local score=0
	local cfg
	cfg=$(node_run "$WORKER_NODE" "sudo sshd -T" || true)

	local root_ok="false" auth_ok="false" tries_ok="false"
	grep -qx 'permitrootlogin no' <<<"$cfg" && root_ok="true"
	check_criterion "sshd: PermitRootLogin no" "$root_ok" && ((score += 2))
	grep -qx 'passwordauthentication no' <<<"$cfg" && grep -qx 'permitemptypasswords no' <<<"$cfg" && auth_ok="true"
	check_criterion "sshd: PasswordAuthentication no and PermitEmptyPasswords no" "$auth_ok" && ((score += 2))
	grep -qx 'maxauthtries 3' <<<"$cfg" && tries_ok="true"
	check_criterion "sshd: MaxAuthTries 3" "$tries_ok" && ((score += 1))

	local keys key_gone="false"
	keys=$(node_run "$WORKER_NODE" "if sudo grep -q 'backdoor@' /root/.ssh/authorized_keys 2>/dev/null; then echo PRESENT; else echo ABSENT; fi" || true)
	[ "$keys" = "ABSENT" ] && key_gone="true"
	check_criterion "No backdoor@ key in /root/.ssh/authorized_keys" "$key_gone" && ((score += 2))

	local alive="false" state
	state=$(node_run "$WORKER_NODE" "systemctl is-active ssh" || true)
	if [ "$state" = "active" ] && minikube ssh -p "$MINIKUBE_PROFILE" -n "$WORKER_NODE" -- true </dev/null >/dev/null 2>&1; then
		alive="true"
	fi
	if check_criterion "ssh is active and minikube ssh to $WORKER_NODE works" "$alive" &&
		{ [ "$root_ok" = "true" ] || [ "$auth_ok" = "true" ] || [ "$tries_ok" = "true" ]; }; then
		((score += 1))
	fi

	Q7_SCORE=$score
	echo "  Question 7 score: $score / 8"
}

# Succeeds if stdin is a seccomp profile with default allow and an errno action on unshare and setns.
seccomp_profile_ok() {
	jq -e '.defaultAction == "SCMP_ACT_ALLOW"
		and (.syscalls // [] | . as $r | all("unshare", "setns"; . as $n | $r | any(.[]; .action == "SCMP_ACT_ERRNO" and (.names | index($n)) != null)))' >/dev/null 2>&1
}

score_q8() {
	print_header "Question 8 | Write a seccomp Profile (7 points)"
	local score=0
	local file="$LOCAL_EXAM_DIR/8/no-unshare.json"
	local path=/var/lib/kubelet/seccomp/profiles/no-unshare.json

	local file_ok="false"
	[ -s "$file" ] && tr -d '\r' <"$file" | seccomp_profile_ok && file_ok="true"
	check_criterion "exam/course/8/no-unshare.json denies unshare and setns, default allow" "$file_ok" && ((score += 1))

	local nodes_ok="true" n
	for n in "$CP_NODE" "$WORKER_NODE"; do
		node_run "$n" "sudo cat $path" | seccomp_profile_ok || nodes_ok="false"
	done
	check_criterion "Profile is installed on both nodes in /var/lib/kubelet/seccomp/profiles" "$nodes_ok" && ((score += 2))

	local tmpl_ok="false"
	"${KCTL[@]}" -n seccomp-lab get deployment sandbox-tool -o json 2>/dev/null |
		jq -e '.spec.template.spec as $s | ($s.containers | length) > 0 and ($s.containers | all(
			(.securityContext.seccompProfile // $s.securityContext.seccompProfile) as $p
			| $p.type == "Localhost" and $p.localhostProfile == "profiles/no-unshare.json"))' >/dev/null 2>&1 && tmpl_ok="true"
	check_criterion "sandbox-tool uses the Localhost profile profiles/no-unshare.json" "$tmpl_ok" && ((score += 1))

	local pod denied="false" out
	pod=$(running_pod seccomp-lab sandbox-tool)
	out=""
	[ -n "$pod" ] && out=$("${KCTL[@]}" -n seccomp-lab exec "$pod" -- sh -c 'unshare -U true >/dev/null 2>&1 && echo ALLOWED || echo DENIED' 2>/dev/null)
	[ "$(probe_says DENIED "$out")" = "true" ] && denied="true"
	check_criterion "unshare -U true fails in the running Pod" "$denied" && ((score += 2))

	local works="false"
	out=""
	[ -n "$pod" ] && out=$("${KCTL[@]}" -n seccomp-lab exec "$pod" -- sh -c 'touch /tmp/x && echo TOUCH_OK' 2>/dev/null)
	[ "$(probe_says TOUCH_OK "$out")" = "true" ] && works="true"
	check_criterion "touch /tmp/x still works in the running Pod" "$works" && [ "$denied" = "true" ] && ((score += 1))

	Q8_SCORE=$score
	echo "  Question 8 score: $score / 7"
}

score_q9() {
	print_header "Question 9 | Limit Resources with ResourceQuota and LimitRange (7 points)"
	local score=0
	local ns="tenant-quota"

	local quota="false"
	"${KCTL[@]}" -n "$ns" get resourcequota tenant-quota -o json 2>/dev/null |
		jq -e '.spec.hard as $h
			| ($h.pods == "10")
			and ($h["requests.cpu"] == "2" or $h["requests.cpu"] == "2000m")
			and ($h["requests.memory"] == "2Gi" or $h["requests.memory"] == "2048Mi")
			and ($h["limits.cpu"] == "4" or $h["limits.cpu"] == "4000m")
			and ($h["limits.memory"] == "4Gi" or $h["limits.memory"] == "4096Mi")
			and ($h["services.nodeports"] == "0")' >/dev/null 2>&1 && quota="true"
	check_criterion "ResourceQuota tenant-quota has the required hard limits" "$quota" && ((score += 2))

	local lr="false"
	"${KCTL[@]}" -n "$ns" get limitrange tenant-defaults -o json 2>/dev/null |
		jq -e '[.spec.limits[] | select(.type == "Container")] | length == 1 and (.[0] as $c
			| ($c.default.cpu == "500m" and $c.default.memory == "256Mi")
			and ($c.defaultRequest.cpu == "100m" and $c.defaultRequest.memory == "128Mi")
			and ($c.max.cpu == "1" or $c.max.cpu == "1000m")
			and ($c.max.memory == "1Gi" or $c.max.memory == "1024Mi"))' >/dev/null 2>&1 && lr="true"
	check_criterion "LimitRange tenant-defaults has the required Container values" "$lr" && ((score += 1))

	q9_pod_yaml() {
		printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: q9-probe}\nspec:\n  containers: [{name: app, image: "busybox:1.36", command: ["sleep", "60"]%s}]\n' "$1"
	}
	local defaults="false" big_denied="false" out
	out=$(q9_pod_yaml "" | "${KCTL[@]}" -n "$ns" create --dry-run=server -o json -f - 2>/dev/null)
	jq -e '.spec.containers[0].resources as $r
		| $r.limits.cpu == "500m" and $r.limits.memory == "256Mi"
		and $r.requests.cpu == "100m" and $r.requests.memory == "128Mi"' <<<"$out" >/dev/null 2>&1 && defaults="true"
	out=$(q9_pod_yaml ', resources: {requests: {cpu: "2"}, limits: {cpu: "2"}}' | "${KCTL[@]}" -n "$ns" create --dry-run=server -f - 2>&1)
	grep -qiE 'maximum cpu|exceeded quota|forbidden' <<<"$out" && ! grep -q 'created' <<<"$out" && big_denied="true"
	check_criterion "A Pod without resources gets the defaults and a 2-CPU Pod is denied" \
		"$([ "$defaults" = "true" ] && [ "$big_denied" = "true" ] && echo true || echo false)" && ((score += 1))

	local np="false"
	out=$(printf 'apiVersion: v1\nkind: Service\nmetadata: {name: q9-probe}\nspec:\n  type: NodePort\n  selector: {app: worker}\n  ports: [{port: 80}]\n' |
		"${KCTL[@]}" -n "$ns" create --dry-run=server -f - 2>&1)
	grep -qiE 'exceeded quota|forbidden' <<<"$out" && ! grep -q 'created' <<<"$out" && np="true"
	check_criterion "A NodePort Service is denied" "$np" && [ "$quota" = "true" ] && ((score += 1))

	local avail="false"
	"${KCTL[@]}" -n "$ns" get deployment worker -o json 2>/dev/null |
		jq -e '.spec.replicas == 3 and .status.availableReplicas == 3' >/dev/null 2>&1 && avail="true"
	check_criterion "worker has 3 available replicas" "$avail" && [ "$quota" = "true" ] && ((score += 2))

	Q9_SCORE=$score
	echo "  Question 9 score: $score / 7"
}

score_q10() {
	print_header "Question 10 | Move Credentials out of a ConfigMap (8 points)"
	local score=0
	local ns="config-lab" pw="Bl11ing-Db-2026!"

	local sec="false"
	[ "$("${KCTL[@]}" -n "$ns" get secret billing-db -o jsonpath='{.data.password}' 2>/dev/null | base64 -d 2>/dev/null)" = "$pw" ] && sec="true"
	check_criterion "Secret billing-db has the key password with the old value" "$sec" && ((score += 2))

	local cm="false"
	"${KCTL[@]}" -n "$ns" get configmap app-config -o json 2>/dev/null |
		jq -e '.data | has("LOG_LEVEL") and has("DB_HOST") and (has("DB_PASSWORD") | not)' >/dev/null 2>&1 && cm="true"
	check_criterion "ConfigMap app-config keeps LOG_LEVEL and DB_HOST and has no DB_PASSWORD" "$cm" && ((score += 1))

	local mount="false"
	"${KCTL[@]}" -n "$ns" get deployment billing -o json 2>/dev/null |
		jq -e '.spec.template.spec as $s
			| [$s.volumes[]? | select(.secret.secretName == "billing-db" and (.secret.defaultMode == 256 or ((.secret.items // []) | length > 0 and all(.[]; .mode == 256)))) | .name] as $v
			| any($s.containers[].volumeMounts[]?; .mountPath == "/etc/billing/db" and .readOnly == true and ([.name] | inside($v)))' >/dev/null 2>&1 && mount="true"
	check_criterion "Secret billing-db is mounted read-only at /etc/billing/db with mode 0400" "$mount" && ((score += 2))

	local pod file_ok="false" env_ok="false" out mode
	pod=$(running_pod "$ns" billing)
	if [ -n "$pod" ]; then
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -- cat /etc/billing/db/password 2>/dev/null)
		mode=$("${KCTL[@]}" -n "$ns" exec "$pod" -- stat -L -c %a /etc/billing/db/password 2>/dev/null)
		[ "$out" = "$pw" ] && [ "$mode" = "400" ] && file_ok="true"
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -- env 2>/dev/null)
		grep -q '^LOG_LEVEL=' <<<"$out" && grep -q '^DB_HOST=' <<<"$out" && ! grep -q '^DB_PASSWORD=' <<<"$out" && env_ok="true"
	fi
	check_criterion "In the Pod /etc/billing/db/password has the value and mode 400" "$file_ok" && ((score += 2))
	check_criterion "In the Pod LOG_LEVEL and DB_HOST are set and DB_PASSWORD is not" "$env_ok" && ((score += 1))

	Q10_SCORE=$score
	echo "  Question 10 score: $score / 8"
}

score_q11() {
	print_header "Question 11 | Pod-to-Pod Encryption with WireGuard (8 points)"
	local score=0
	local ns="crypto-lab" key_ann='projectcalico.org/WireguardPublicKey'

	local enabled="false"
	[ "$("${KCTL[@]}" get felixconfiguration.crd.projectcalico.org default -o jsonpath='{.spec.wireguardEnabled}' 2>/dev/null)" = "true" ] && enabled="true"
	check_criterion "FelixConfiguration default has wireguardEnabled: true" "$enabled" && ((score += 2))

	local nodes_json keys_ok="false" m02_key
	nodes_json=$("${KCTL[@]}" get nodes -o json 2>/dev/null)
	jq -e --arg a "$key_ann" '(.items | length) == 2 and all(.items[]; (.metadata.annotations[$a] // "") != "")' <<<"$nodes_json" >/dev/null 2>&1 && keys_ok="true"
	check_criterion "Both nodes have a WireGuard public key" "$keys_ok" && ((score += 2))

	local file_ok="false"
	m02_key=$(jq -r --arg a "$key_ann" --arg n "$WORKER_NODE" '.items[] | select(.metadata.name == $n) | .metadata.annotations[$a] // ""' <<<"$nodes_json" 2>/dev/null)
	[ -n "$m02_key" ] && [ "$(read_word "$LOCAL_EXAM_DIR/11/m02-pubkey.txt")" = "$m02_key" ] && file_ok="true"
	check_criterion "m02-pubkey.txt holds the public key of $WORKER_NODE" "$file_ok" && ((score += 1))

	local pod reach="false" grew="false" before="" after="" out i
	local tx=/sys/class/net/wireguard.cali/statistics/tx_bytes
	pod=$(running_pod "$ns" client)
	if [ -n "$pod" ]; then
		before=$(node_run "$CP_NODE" "cat $tx 2>/dev/null")
		# shellcheck disable=SC2016 # expands in the Pod
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -- sh -c 'ok=0; for i in $(seq 1 30); do wget -q -T 5 -O /dev/null http://server-svc && ok=$((ok+1)); done; echo REACHED_$ok' 2>/dev/null)
		after=$(node_run "$CP_NODE" "cat $tx 2>/dev/null")
		grep -q 'REACHED_30' <<<"$out" && reach="true"
		i=0
		[[ "$before" =~ ^[0-9]+$ ]] && [[ "$after" =~ ^[0-9]+$ ]] && i=$((after - before))
		[ "$i" -ge 5000 ] && grew="true"
	fi
	check_criterion "client reaches server-svc" "$reach" && [ "$enabled" = "true" ] && ((score += 1))
	check_criterion "tx_bytes of wireguard.cali on $CP_NODE grows during the requests" "$grew" && ((score += 2))

	Q11_SCORE=$score
	echo "  Question 11 score: $score / 8"
}

score_q12() {
	print_header "Question 12 | Shared Volume with fsGroup (8 points)"
	local score=0
	local ns="share-lab"
	local dep
	dep=$("${KCTL[@]}" -n "$ns" get deployment report-gen -o json 2>/dev/null)

	local pod_ok="false" ctr_ok="false"
	jq -e '.spec.template.spec.securityContext as $c
		| $c.runAsUser == 2000 and $c.runAsGroup == 3000 and $c.fsGroup == 4000 and $c.runAsNonRoot == true' <<<"$dep" >/dev/null 2>&1 && pod_ok="true"
	check_criterion "Pod securityContext has runAsUser 2000, runAsGroup 3000, fsGroup 4000, runAsNonRoot" "$pod_ok" && ((score += 2))
	jq -e '(.spec.template.spec.containers | length) == 2 and all(.spec.template.spec.containers[];
		.securityContext.allowPrivilegeEscalation == false
		and (.securityContext.capabilities.drop // [] | index("ALL")) != null
		and .securityContext.readOnlyRootFilesystem == true)' <<<"$dep" >/dev/null 2>&1 && ctr_ok="true"
	check_criterion "Both containers: no privilege escalation, drop ALL, read-only root filesystem" "$ctr_ok" && ((score += 2))

	local pod id_ok="false" file_ok="false" out
	pod=$(running_pod "$ns" report-gen)
	if [ -n "$pod" ]; then
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -c writer -- id 2>/dev/null)
		grep -q 'uid=2000' <<<"$out" && grep -q 'gid=3000' <<<"$out" && grep -Eq 'groups=([^ ]*,)?4000([(,]|$)' <<<"$out" && id_ok="true"
		# shellcheck disable=SC2016 # expands in the Pod
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -c writer -- sh -c 'echo "$(stat -c "%g %Y" /data/report.txt) $(date +%s)"' 2>/dev/null)
		read -r g m n <<<"$out"
		[[ "$m" =~ ^[0-9]+$ ]] && [[ "$n" =~ ^[0-9]+$ ]] && [ "$g" = "4000" ] && [ $((n - m)) -le 60 ] && file_ok="true"
	fi
	check_criterion "id in writer shows uid 2000, gid 3000 and group 4000" "$id_ok" && ((score += 2))
	check_criterion "/data/report.txt has group 4000 and changed in the last 60 seconds" "$file_ok" && ((score += 1))

	local saved="false" txt
	txt=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/12/id.txt"; } 2>/dev/null)
	grep -q 'uid=2000' <<<"$txt" && grep -q 'gid=3000' <<<"$txt" && saved="true"
	check_criterion "id.txt contains uid=2000 and gid=3000" "$saved" && ((score += 1))

	Q12_SCORE=$score
	echo "  Question 12 score: $score / 8"
}

score_q13() {
	print_header "Question 13 | Scan a Pod Manifest with kubesec (8 points)"
	local score=0
	local ns="kubesec-lab"
	local report="$LOCAL_EXAM_DIR/13/kubesec.json"

	local rep_ok="false"
	jq -e '[.[] | select((.object // "") | startswith("Pod/kubesec-demo."))] as $o
		| ($o | length) > 0 and all($o[]; .valid == true and .score >= 8 and ((.scoring.critical // []) | length) == 0)' "$report" >/dev/null 2>&1 && rep_ok="true"
	check_criterion "kubesec.json: Pod/kubesec-demo is valid, score >= 8, no critical entries" "$rep_ok" && ((score += 2))

	local pod
	pod=$("${KCTL[@]}" -n "$ns" get pod kubesec-demo -o json 2>/dev/null)

	local priv_ok="false" user_ok="false" res_ok="false" run_ok="false"
	jq -e '(.spec.hostPID // false) == false
		and all((.spec.containers + (.spec.initContainers // []))[]; (.securityContext.privileged // false) == false)' <<<"$pod" >/dev/null 2>&1 && priv_ok="true"
	check_criterion "Live Pod is not privileged and has no hostPID" "$priv_ok" && ((score += 2))

	jq -e '.spec.securityContext as $p | all(.spec.containers[];
		((.securityContext.runAsNonRoot // $p.runAsNonRoot) == true)
		and ((.securityContext.runAsUser // $p.runAsUser // 0) > 10000)
		and .securityContext.readOnlyRootFilesystem == true
		and ((.securityContext.capabilities.drop // []) | index("ALL")) != null)' <<<"$pod" >/dev/null 2>&1 && user_ok="true"
	check_criterion "Live Pod: runAsNonRoot, UID > 10000, read-only root filesystem, drops ALL" "$user_ok" && ((score += 2))

	jq -e '.spec.securityContext as $p | all(.spec.containers[];
		(.resources.requests.cpu // "") != "" and (.resources.requests.memory // "") != ""
		and (.resources.limits.cpu // "") != "" and (.resources.limits.memory // "") != ""
		and ((.securityContext.seccompProfile.type // $p.seccompProfile.type // "") | IN("RuntimeDefault", "Localhost")))' <<<"$pod" >/dev/null 2>&1 && res_ok="true"
	check_criterion "Live Pod: CPU and memory requests and limits, seccomp profile" "$res_ok" && ((score += 1))

	jq -e 'any(.status.conditions[]?; .type == "Ready" and .status == "True")
		and (.spec.containers | length) == 1
		and .spec.containers[0].image == "busybox:1.36"
		and .spec.containers[0].command == ["sleep", "3600"]' <<<"$pod" >/dev/null 2>&1 && run_ok="true"
	check_criterion "Pod is Running and Ready with image busybox:1.36 and command sleep 3600" "$run_ok" && ((score += 1))

	Q13_SCORE=$score
	echo "  Question 13 score: $score / 8"
}

score_q14() {
	print_header "Question 14 | Lint a Deployment with KubeLinter (7 points)"
	local score=0
	local ns="lint-lab" dir="$LOCAL_EXAM_DIR/14"
	local file="$dir/deployment.yaml"

	local lint_ok="false" tmp
	if ! command -v kube-linter >/dev/null 2>&1; then
		check_criterion "kube-linter is not installed: install it (see PREREQUISITES.md) to score this question" "false"
	else
		tmp=$(mktemp -d)
		[ -f "$file" ] && ! grep -q 'ignore-check.kube-linter.io' "$file" &&
			[ -z "$(find "$dir" -maxdepth 1 -name '*kube-linter.y*ml' 2>/dev/null)" ] &&
			(cd "$tmp" && kube-linter lint "$file" >/dev/null 2>&1) && lint_ok="true"
		rm -rf "$tmp"
		check_criterion "kube-linter lint exits 0 on deployment.yaml, no ignore annotations, no config file" "$lint_ok" && ((score += 3))
	fi

	local txt_ok="false"
	grep -qi 'no lint errors found' "$dir/lint.txt" 2>/dev/null && ! grep -Eqi 'found [0-9]+ lint errors|\(check: ' "$dir/lint.txt" && txt_ok="true"
	check_criterion "lint.txt says no lint errors were found" "$txt_ok" && ((score += 1))

	local want_image="" live_ok="false"
	want_image=$("${KCTL[@]}" create --dry-run=client -f "$file" -o json 2>/dev/null |
		jq -rs '[.[] | if .kind == "List" then .items[] else . end | select(.kind == "Deployment" and .metadata.name == "lint-demo")][0].spec.template.spec.containers[0].image // ""')
	if [ "$lint_ok" = "true" ] && [ -n "$want_image" ]; then
		"${KCTL[@]}" -n "$ns" get deployment lint-demo -o json 2>/dev/null |
			jq -e --arg i "$want_image" '.spec.template.spec.containers[0].image == $i and (.status.availableReplicas // 0) >= 1' >/dev/null 2>&1 && live_ok="true"
	fi
	check_criterion "Deployment lint-demo in $ns uses the image of the file and is available" "$live_ok" && ((score += 3))

	Q14_SCORE=$score
	echo "  Question 14 score: $score / 7"
}

score_q15() {
	print_header "Question 15 | Minimize the Base Image (8 points)"
	local score=0
	local ns="image-lab" img="docker.io/cks/report:1.0" max_size=10000000

	local n info user size user_ok="false" size_ok="false"
	for n in "$CP_NODE" "$WORKER_NODE"; do
		info=$(node_run "$n" "sudo crictl inspecti $img 2>/dev/null" | jq -r '[.info.imageSpec.config.User // "", .status.size // "0"] | @tsv' 2>/dev/null)
		IFS=$'\t' read -r user size <<<"$info"
		if [[ "$user" =~ ^10001(:.*)?$ ]]; then
			user_ok="true"
			[[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -lt "$max_size" ] && size_ok="true"
		fi
	done
	check_criterion "Image cks/report:1.0 on a node has user 10001" "$user_ok" && ((score += 2))
	check_criterion "Image size is under 10 MB" "$size_ok" && ((score += 1))

	local pod alpine_ok="false" dep_ok="false" id_ok="false" out
	local sel
	sel=$("${KCTL[@]}" -n "$ns" get deployment report -o json 2>/dev/null | jq -r '(.spec.selector.matchLabels // {}) | to_entries | map("\(.key)=\(.value)") | join(",")')
	[ -n "$sel" ] && pod=$("${KCTL[@]}" -n "$ns" get pods -l "$sel" --field-selector=status.phase=Running \
		--sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null)
	if [ -n "$pod" ]; then
		"${KCTL[@]}" -n "$ns" exec "$pod" -- test -f /etc/alpine-release >/dev/null 2>&1 && alpine_ok="true"
		out=$("${KCTL[@]}" -n "$ns" exec "$pod" -- id -u 2>/dev/null | tr -d '\r[:space:]')
		[ "$out" = "10001" ] && id_ok="true"
	fi
	check_criterion "Container has /etc/alpine-release" "$alpine_ok" && ((score += 1))

	"${KCTL[@]}" -n "$ns" get deployment report -o json 2>/dev/null |
		jq -e '.spec.template.spec.containers | any(.imagePullPolicy == "Never" and (.image == "cks/report:1.0" or .image == "docker.io/cks/report:1.0"))' >/dev/null 2>&1 && dep_ok="true"
	check_criterion "Deployment report: imagePullPolicy Never, image cks/report:1.0" "$dep_ok" && ((score += 1))
	check_criterion "Pod is Running and id -u is 10001" "$id_ok" && ((score += 2))

	local df_ok="false" df="$LOCAL_EXAM_DIR/15/Dockerfile"
	[ -s "$df" ] && ! grep -Eiq '^[^#]*(apt-get|apk +add)' "$df" && grep -Eiq '^[[:space:]]*USER[[:space:]]+[^[:space:]]' "$df" && df_ok="true"
	check_criterion "Dockerfile has no apt-get or apk add and has a USER line" "$df_ok" && ((score += 1))

	Q15_SCORE=$score
	echo "  Question 15 score: $score / 8"
}

# Prints the SHA256 hex digest of a file.
file_sha256() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

score_q16() {
	print_header "Question 16 | Find Leaked Secrets with Trivy (8 points)"
	local score=0
	local dir="$LOCAL_EXAM_DIR/16" app="$LOCAL_EXAM_DIR/16/app"
	local expected="app/certs/dev.key
app/config/settings.py
app/scripts/deploy.sh"

	local rep_ok="false" f
	if [ -s "$dir/secrets.json" ]; then
		rep_ok="true"
		for f in certs/dev.key config/settings.py scripts/deploy.sh; do
			jq -e --arg f "$f" 'any(.Results[]?; ((.Target // "") == $f or ((.Target // "") | endswith("/" + $f))) and ((.Secrets // []) | length) > 0)' "$dir/secrets.json" >/dev/null 2>&1 || rep_ok="false"
		done
	fi
	check_criterion "secrets.json has findings for the 3 files with secrets" "$rep_ok" && ((score += 2))

	local list_ok="false" got
	got=$(read_lines "$dir/files.txt" | sed -e 's#^\./##' -e 's#^app/##' -e 's#^#app/#' | sort -u)
	[ "$got" = "$expected" ] && list_ok="true"
	check_criterion "files.txt lists the 3 files with secrets" "$list_ok" && ((score += 2))

	local clean_ok="false" tmp
	if ! command -v trivy >/dev/null 2>&1; then
		check_criterion "trivy is not installed: install it (see PREREQUISITES.md) to score this question" "false"
	else
		if [ -f "$app/config/settings.py" ]; then
			tmp=$(mktemp -d)
			(cd "$tmp" && trivy fs --quiet --scanners secret --format json "$app" 2>/dev/null) |
				jq -e '[.Results[]?.Secrets[]?] | length == 0' >/dev/null 2>&1 && clean_ok="true"
			rm -rf "$tmp"
		fi
		check_criterion "New trivy scan of app/ finds no secrets and config/settings.py still exists" "$clean_ok" && ((score += 3))
	fi

	local same_ok="false" sum rel
	if [ "$clean_ok" = "true" ] && [ -s "$dir/.clean.sha256" ]; then
		same_ok="true"
		while read -r sum rel; do
			[ "$(file_sha256 "$dir/$rel" 2>/dev/null)" = "$sum" ] || same_ok="false"
		done <"$dir/.clean.sha256"
	fi
	check_criterion "Clean files are unchanged" "$same_ok" && ((score += 1))

	Q16_SCORE=$score
	echo "  Question 16 score: $score / 8"
}

score_q17() {
	print_header "Question 17 | Override a Falco Default Rule (8 points)"
	local score=0 rule="Terminal shell in container"
	local shell_re='^([^ ]+: [A-Za-z]+ )?Shell in container: '

	local logs alerts
	logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --tail=-1 2>/dev/null)
	alerts=$(jq -R -c --arg r "$rule" 'fromjson? | select(type == "object" and .rule == $r)' <<<"$logs" 2>/dev/null)

	local fired="false"
	[ -n "$alerts" ] && fired="true"
	check_criterion "Falco logs a JSON alert of the rule '$rule'" "$fired" && ((score += 2))

	local override_ok="false" overridden
	overridden=$(jq -c --arg re "$shell_re" 'select(.priority == "Error" and ((.output // "") | test($re)))' <<<"$alerts" 2>/dev/null)
	[ -n "$overridden" ] && override_ok="true"
	check_criterion "The alert has priority Error and the output starts with 'Shell in container:'" "$override_ok" && ((score += 2))

	local fields_ok="false"
	jq -e -s 'any(.[]; (.output | contains("ns=falco-lab3")) and (.output | contains("pod=toolbox-")))' <<<"$overridden" >/dev/null 2>&1 &&
		fields_ok="true"
	check_criterion "The alert output has ns=falco-lab3 and pod=toolbox-" "$fields_ok" && ((score += 1))

	local saved_ok="false" saved key
	saved=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/17/alert.json"; } 2>/dev/null | grep -v '^[[:space:]]*$')
	if [ -n "$saved" ] && [ "$(wc -l <<<"$saved" | tr -d ' ')" = "1" ]; then
		key=$(jq -c --arg r "$rule" 'select(.rule == $r) | [.time, .output]' <<<"$saved" 2>/dev/null)
		[ -n "$key" ] && jq -e -s --argjson k "$key" 'any(.[]; [.time, .output] == $k)' <<<"$alerts" >/dev/null 2>&1 &&
			saved_ok="true"
	fi
	check_criterion "exam/course/17/alert.json is one JSON alert line that is in the Falco logs" "$saved_ok" && ((score += 2))

	local default_ok="false" pods p block
	if [ "$fired" = "true" ] && [ "$override_ok" = "true" ]; then
		pods=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get pods -l app.kubernetes.io/name=falco -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)
		[ -n "$pods" ] && default_ok="true"
		for p in $pods; do
			block=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" exec "$p" -c falco -- cat /etc/falco/falco_rules.yaml 2>/dev/null |
				awk -v r="- rule: $rule" '$0 == r { on = 1; next } on && /^- (rule|macro|list):/ { exit } on')
			if ! grep -q '^  output: ' <<<"$block" || grep -q 'Shell in container:' <<<"$block" ||
				grep -qiE '^  priority: *ERROR' <<<"$block"; then
				default_ok="false"
			fi
		done
	fi
	check_criterion "falco_rules.yaml still has the original rule (counts only when the override fires)" "$default_ok" && ((score += 1))

	Q17_SCORE=$score
	echo "  Question 17 score: $score / 8"
}

# Prints the names of the Pods in a namespace that are not being deleted.
live_pods() {
	"${KCTL[@]}" -n "$1" get pods -o json 2>/dev/null |
		jq -r '.items[] | select(.metadata.deletionTimestamp == null) | .metadata.name'
}

score_q18() {
	print_header "Question 18 | Find Mutable Pods (7 points)"
	local score=0 ns="immutable-audit"

	local listed="false"
	[ "$(read_lines "$LOCAL_EXAM_DIR/18/mutable.txt" | tr '\n' ' ')" = "legacy metrics queue sidecar-pod " ] && listed="true"
	check_criterion "exam/course/18/mutable.txt lists exactly the mutable Pods" "$listed" && ((score += 3))

	local pods gone="true" p
	pods=$(live_pods "$ns")
	for p in legacy metrics queue sidecar-pod; do
		grep -qx "$p" <<<"$pods" && gone="false"
	done
	check_criterion "The mutable Pods are deleted" "$gone" && ((score += 2))

	local kept="true"
	for p in frontend cache; do
		grep -qx "$p" <<<"$pods" || kept="false"
		[ "$(pod_ready "$ns" "$p")" = "true" ] || kept="false"
	done
	if check_criterion "The immutable Pods frontend and cache still run" "$kept" && [ "$gone" = "true" ]; then
		((score += 2))
	fi

	Q18_SCORE=$score
	echo "  Question 18 score: $score / 7"
}

score_q19() {
	print_header "Question 19 | Audit Log Forensics (8 points)"
	local score=0 ns="payments" dir="$LOCAL_EXAM_DIR/19"
	local sa="system:serviceaccount:payments:reporter"

	check_criterion "ip.txt holds the outside IP" "$([ "$(read_word "$dir/ip.txt")" = "203.0.113.77" ] && echo true || echo false)" &&
		((score += 1))
	check_criterion "secrets.txt lists the Secrets read from that IP" \
		"$([ "$(read_lines "$dir/secrets.txt" | tr '\n' ' ')" = "db-password stripe-api-key webhook-hmac " ] && echo true || echo false)" &&
		((score += 2))
	check_criterion "forbidden.txt holds the number of forbidden requests from that IP" \
		"$([ "$(read_word "$dir/forbidden.txt")" = "10" ] && echo true || echo false)" && ((score += 1))

	local rb_ok="false"
	! "${KCTL[@]}" -n "$ns" get rolebinding reporter-secrets >/dev/null 2>&1 &&
		[ "$(can_i "$sa" get secrets -n "$ns")" = "no" ] &&
		"${KCTL[@]}" -n "$ns" get rolebinding ops-admin developers-view >/dev/null 2>&1 && rb_ok="true"
	check_criterion "RoleBinding reporter-secrets is gone, reporter cannot get Secrets, the other RoleBindings are kept" "$rb_ok" &&
		((score += 2))

	local sa_ok="false" uid baseline
	uid=$("${KCTL[@]}" -n "$ns" get serviceaccount reporter -o jsonpath='{.metadata.uid}' 2>/dev/null)
	baseline=$(read_word "$dir/.baseline")
	[ -n "$uid" ] && [ -n "$baseline" ] && [ "$(hash_answer "$uid")" != "$baseline" ] && sa_ok="true"
	check_criterion "ServiceAccount reporter exists with a new UID" "$sa_ok" && ((score += 2))

	Q19_SCORE=$score
	echo "  Question 19 score: $score / 8"
}

score_q20() {
	print_header "Question 20 | Container Forensics with crictl (8 points)"
	local score=0 ns="forensics-lab" dir="$LOCAL_EXAM_DIR/20"

	check_criterion "deployment.txt names the Deployment" "$([ "$(read_word "$dir/deployment.txt")" = "cache" ] && echo true || echo false)" &&
		((score += 2))
	check_criterion "path.txt holds the path of the executable" \
		"$([ "$(read_word "$dir/path.txt")" = "/tmp/.cache/kworker-upd" ] && echo true || echo false)" && ((score += 2))

	local sum_ok="false" sum baseline
	sum=$({ tr -d '\r' <"$dir/sha256.txt"; } 2>/dev/null | awk 'NF { print tolower($1); exit }')
	baseline=$(read_word "$dir/.baseline")
	[ -n "$sum" ] && [ -n "$baseline" ] && [ "$(hash_answer "$sum")" = "$baseline" ] && sum_ok="true"
	check_criterion "sha256.txt holds the SHA256 of the executable" "$sum_ok" && ((score += 2))

	local deps_ok="false" d
	if ! "${KCTL[@]}" -n "$ns" get deployment cache >/dev/null 2>&1; then
		deps_ok="true"
		for d in api worker; do
			[ "$("${KCTL[@]}" -n "$ns" get deployment "$d" -o jsonpath='{.status.availableReplicas}' 2>/dev/null)" = "1" ] || deps_ok="false"
		done
	fi
	check_criterion "Deployment cache is deleted, api and worker are available" "$deps_ok" && ((score += 2))

	Q20_SCORE=$score
	echo "  Question 20 score: $score / 8"
}

# === END SCORING FUNCTIONS ===
