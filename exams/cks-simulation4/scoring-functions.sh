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

# Prints a file without CR, LF and blanks, for one-word answers.
read_word() {
	{ tr -d '\r\n[:space:]' <"$1"; } 2>/dev/null
}

# Prints the non-empty lines of a file, without CR and blanks, sorted.
read_lines() {
	{ tr -d '\r[:blank:]' <"$1"; } 2>/dev/null | grep -v '^$' | sort -u
}

# Prints a file as base64 on one line. Keeps every byte, also a final newline.
b64_file() {
	{ base64 <"$1" | tr -d '\n'; } 2>/dev/null
}

# Prints "true" if an octal file mode is 600 or more restrictive.
mode_600() {
	[[ "$1" =~ ^[0-7]{3,4}$ ]] && (((8#$1 & 8#7177) == 0)) && echo true || echo false
}

# Name of the newest Running Pod with the label app=<name>.
running_pod() {
	"${KCTL[@]}" -n "$1" get pods -l app="$2" --field-selector=status.phase=Running \
		--sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null
}

# jq functions for the CiliumNetworkPolicy checks. A selector label can carry
# the "k8s:" prefix or not.
# shellcheck disable=SC2016 # jq variables
CNP_JQ_DEFS='
def ports: [(.toPorts // [])[] | (.ports // [])[] | {port: (.port | tostring), protocol: ((.protocol // "ANY") | ascii_upcase)}];
def lbl($k): (.matchLabels // {}) | (.[$k] // .["k8s:" + $k]);
def nsof: lbl("io.kubernetes.pod.namespace");
def empty_sel: ((.matchLabels // {}) | length == 0) and ((.matchExpressions // []) | length == 0);
def cidrs: [((.toCIDR // [])[]), ((.toCIDRSet // [])[] | .cidr)];
'

# cnp_check JSON FILTER: prints "true" if the jq filter (after the defs) is
# true for the policy JSON.
cnp_check() {
	jq -e "$CNP_JQ_DEFS $2" <<<"$1" >/dev/null 2>&1 && echo true || echo false
}

# Prints the rule block "- rule: NAME" from Falco rules text on stdin.
falco_rule_block() {
	awk -v r="$1" '
		function clean(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); gsub(/^["\047]|["\047]$/, "", s); return s }
		/^- (rule|macro|list):/ { on = 0 }
		/^- rule:/ { n = $0; sub(/^- rule:/, "", n); if (clean(n) == r) on = 1 }
		on'
}

# Prints the condition of a Falco rule block on stdin, also when it spans lines.
falco_condition() {
	awk '
		/^[ \t]*condition:/ { on = 1; sub(/^[^:]*condition:/, ""); print; next }
		on && /^[ \t]*(rule|desc|output|priority|tags|enabled|source|exceptions|override|append|required_engine_version|warn_evttypes|skip-if-unknown-filter):/ { on = 0 }
		on'
}

# === SCORING FUNCTIONS (one score_qN per question, appended below) ===

score_q1() {
	print_header "Question 1 | kubeconfig Contexts and Client Certificates (5 points)"
	local score=0 dir="$LOCAL_EXAM_DIR/1"
	local want_cert want_org
	want_cert=$(sed -n 's/^cert=//p' "$dir/.baseline" 2>/dev/null)
	want_org=$(sed -n 's/^org=//p' "$dir/.baseline" 2>/dev/null)

	local ctx="false"
	[ "$(read_lines "$dir/contexts")" = "$(printf '%s\n' team-a@lab team-b@lab auditor@lab | sort -u)" ] && ctx="true"
	check_criterion "exam/course/1/contexts lists the three contexts" "$ctx" && ((score += 1))

	local cert="false" fp
	if grep -q -- '-----BEGIN CERTIFICATE-----' "$dir/auditor.crt" 2>/dev/null; then
		fp=$(openssl x509 -in "$dir/auditor.crt" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)
		[ -n "$fp" ] && [ -n "$want_cert" ] && [ "$(hash_answer "$fp")" = "$want_cert" ] && cert="true"
	fi
	check_criterion "exam/course/1/auditor.crt is the decoded PEM certificate of user auditor" "$cert" && ((score += 3))

	local org="false" got
	got=$(read_word "$dir/auditor-org")
	[ -n "$got" ] && [ -n "$want_org" ] && [ "$(hash_answer "$got")" = "$want_org" ] && org="true"
	check_criterion "exam/course/1/auditor-org holds the organization of the certificate" "$org" && ((score += 1))

	Q1_SCORE=$score
	echo "  Question 1 score: $score / 5"
}

score_q2() {
	print_header "Question 2 | kube-bench on Both Nodes (8 points)"
	local score=0 cp wk
	# shellcheck disable=SC2016 # expands on the node
	cp=$(node_run "$CP_NODE" 'echo "etcd=$(sudo stat -c %U:%G /var/lib/minikube/etcd)"; echo "admin=$(sudo stat -c %a /etc/kubernetes/admin.conf)"')
	# shellcheck disable=SC2016 # expands on the node
	wk=$(node_run "$WORKER_NODE" 'echo "kubelet=$(sudo stat -c %a /var/lib/kubelet/config.yaml)"')

	local etcd="false"
	grep -qx 'etcd=etcd:etcd' <<<"$cp" && etcd="true"
	check_criterion "1.1.12: /var/lib/minikube/etcd on cks-dojo is owned by etcd:etcd" "$etcd" && ((score += 2))

	check_criterion "1.1.13: /etc/kubernetes/admin.conf on cks-dojo has mode 600 or stricter" \
		"$(mode_600 "$(sed -n 's/^admin=//p' <<<"$cp")")" && ((score += 2))

	check_criterion "4.1.9: /var/lib/kubelet/config.yaml on cks-dojo-m02 has mode 600 or stricter" \
		"$(mode_600 "$(sed -n 's/^kubelet=//p' <<<"$wk")")" && ((score += 2))

	local f want got
	for f in master node; do
		want="[PASS] 1.1.12 [PASS] 1.1.13 "
		[ "$f" = "node" ] && want="[PASS] 4.1.9 "
		got=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/2/$f.txt"; } 2>/dev/null |
			grep -oE '^\[(PASS|FAIL|WARN)\] [0-9]+(\.[0-9]+)+' | sort -u | tr '\n' ' ')
		check_criterion "exam/course/2/$f.txt shows only ${want% }" \
			"$([ "$got" = "$want" ] && echo true || echo false)" && ((score += 1))
	done

	Q2_SCORE=$score
	echo "  Question 2 score: $score / 8"
}

score_q3() {
	print_header "Question 3 | Harden the Docker Daemon (9 points)"
	local score=0 out
	# shellcheck disable=SC2016 # expands on the node
	out=$(node_run "$WORKER_NODE" '
d="sudo docker"
echo "icc=$($d network inspect bridge --format "{{index .Options \"com.docker.network.bridge.enable_icc\"}}" 2>/dev/null)"
echo "secopt=$($d info --format "{{json .SecurityOptions}}" 2>/dev/null)"
for c in web client; do
	echo "$c=$($d inspect $c --format "{{.State.Running}}|{{.Config.Image}}|{{json .Config.Cmd}}|{{.HostConfig.ReadonlyRootfs}}|{{json .HostConfig.CapDrop}}|{{.Config.User}}|{{.HostConfig.Memory}}|{{.HostConfig.RestartPolicy.Name}}|{{if index .NetworkSettings.Networks \"bridge\"}}bridge{{end}}" 2>/dev/null)"
done
ip=$($d inspect web --format "{{with index .NetworkSettings.Networks \"bridge\"}}{{.IPAddress}}{{end}}" 2>/dev/null)
echo "local=$($d exec web wget -T 3 -qO- http://127.0.0.1:8080/hostname 2>&1 | head -c 100)"
[ -n "$ip" ] && echo "cross=$($d exec client wget -T 3 -qO- http://$ip:8080/hostname 2>&1 | head -c 100)"
true')

	check_criterion "Docker disables inter-container communication on the default bridge" \
		"$(grep -qx 'icc=false' <<<"$out" && echo true || echo false)" && ((score += 2))
	check_criterion "Docker sets no-new-privileges for all containers" \
		"$(grep -q '^secopt=.*name=no-new-privileges' <<<"$out" && echo true || echo false)" && ((score += 1))

	local running image cmd ro capdrop user mem restart net
	IFS='|' read -r running image cmd ro capdrop user mem restart net <<<"$(sed -n 's/^web=//p' <<<"$out")"
	local web_up="false" web_hard="false"
	[ "$running" = "true" ] && [ "$image" = "busybox:1.36" ] && grep -q '"httpd"' <<<"$cmd" && web_up="true"
	check_criterion "Container web runs busybox:1.36 with httpd" "$web_up" && ((score += 1))
	[ "$ro" = "true" ] && grep -qi '"all"' <<<"$capdrop" && [[ "$user" =~ ^1000(:|$) ]] &&
		[ "$mem" = "67108864" ] && [ "$restart" = "unless-stopped" ] && web_hard="true"
	check_criterion "web: read-only rootfs, all capabilities dropped, user 1000, 64 MiB, unless-stopped" "$web_hard" && ((score += 2))

	IFS='|' read -r running image cmd ro capdrop user mem restart net <<<"$(sed -n 's/^client=//p' <<<"$out")"
	local client_ok="false"
	[ "$running" = "true" ] && [ "$ro" = "true" ] && [[ "$user" =~ ^1000(:|$) ]] && [ "$net" = "bridge" ] && client_ok="true"
	check_criterion "Container client runs on the default bridge, read-only, as user 1000" "$client_ok" && ((score += 1))

	local local_out cross_out blocked="false"
	local_out=$(sed -n 's/^local=//p' <<<"$out")
	cross_out=$(sed -n 's/^cross=//p' <<<"$out")
	[ -n "$local_out" ] && [[ "$local_out" != wget:* ]] && [[ "$cross_out" == wget:* ]] && blocked="true"
	check_criterion "web answers locally, but client cannot reach web" "$blocked" && ((score += 2))

	Q3_SCORE=$score
	echo "  Question 3 score: $score / 9"
}

score_q4() {
	print_header "Question 4 | Secret Values without Surprises (6 points)"
	local score=0 ns="mail-relay"

	local smtp="false"
	"${KCTL[@]}" -n "$ns" get secret smtp-auth -o json 2>/dev/null |
		jq -e '.data.password == "UmVsYXktUGFzcy00NzEx" and .data.user == "cmVsYXlAZXhhbXBsZS5jb20="' >/dev/null 2>&1 && smtp="true"
	check_criterion "smtp-auth: password has no trailing newline, user is unchanged" "$smtp" && ((score += 2))

	local key="false"
	[ "$(b64_file "$LOCAL_EXAM_DIR/4/api-key")" = "YWstN0hxMi1acDl4LUxtNGM=" ] && key="true"
	check_criterion "exam/course/4/api-key holds exactly the decoded value" "$key" && ((score += 2))

	local ca="false" data want
	data=$("${KCTL[@]}" -n "$ns" get secret relay-ca -o jsonpath='{.data.ca\.crt}' 2>/dev/null)
	want=$(b64_file "$LOCAL_EXAM_DIR/4/relay-ca.crt")
	[ -n "$want" ] && [ "$data" = "$want" ] && ca="true"
	check_criterion "Secret relay-ca has the key ca.crt with the file content, byte for byte" "$ca" && ((score += 2))

	Q4_SCORE=$score
	echo "  Question 4 score: $score / 6"
}

score_q5() {
	print_header "Question 5 | Rotate an Immutable Secret (6 points)"
	local score=0 ns="orders" want="MHJkZXJzLVIwdGF0ZWQtMjAyNg=="
	# shellcheck disable=SC2016 # expands in the container
	local probe='printf %s "$DB_PASSWORD" | base64'

	local sec="false"
	"${KCTL[@]}" -n "$ns" get secret db-con -o json 2>/dev/null |
		jq -e --arg w "$want" '.immutable == true and .data.DB_PASSWORD == $w' >/dev/null 2>&1 && sec="true"
	check_criterion "Secret db-con is immutable and has the new password without newline" "$sec" && ((score += 2))

	local sync="false"
	[ "$(pod_ready "$ns" order-sync)" = "true" ] &&
		[ "$("${KCTL[@]}" -n "$ns" exec order-sync -- sh -c "$probe" 2>/dev/null | tr -d '\r\n')" = "$want" ] && sync="true"
	check_criterion "Pod order-sync runs with the new password" "$sync" && ((score += 2))

	local api="false" pod
	if [ "$(deploy_rolled_out "$ns" order-api)" = "true" ]; then
		pod=$(running_pod "$ns" order-api)
		[ -n "$pod" ] && [ "$("${KCTL[@]}" -n "$ns" exec "$pod" -- sh -c "$probe" 2>/dev/null | tr -d '\r\n')" = "$want" ] && api="true"
	fi
	check_criterion "Deployment order-api runs with the new password" "$api" && ((score += 2))

	Q5_SCORE=$score
	echo "  Question 5 score: $score / 6"
}

score_q6() {
	print_header "Question 6 | ConfigMap to Secret (5 points)"
	local score=0 ns="reporting"
	local db="host=reports-db.reporting.svc
user=report
password=R3port-View-99"
	local db_nl db_no tok
	db_nl=$(printf '%s\n' "$db" | base64 | tr -d '\n')
	db_no=$(printf '%s' "$db" | base64 | tr -d '\n')
	tok=$(printf '%s' "tok-5f2b9c1d7e" | base64 | tr -d '\n')

	local sec="false"
	"${KCTL[@]}" -n "$ns" get secret app-data -o json 2>/dev/null |
		jq -e --arg a "$db_nl" --arg b "$db_no" --arg t "$tok" \
			'(.data | keys) == ["api.token", "db.conf"] and (.data["db.conf"] == $a or .data["db.conf"] == $b) and .data["api.token"] == $t' \
			>/dev/null 2>&1 && sec="true"
	check_criterion "Secret app-data has the keys db.conf and api.token with the old values" "$sec" && ((score += 2))

	local mount="false"
	"${KCTL[@]}" -n "$ns" get deployment report-ui -o json 2>/dev/null |
		jq -e '.spec.template.spec as $s
			| ([$s.volumes[]? | select(.configMap.name == "app-data")] | length == 0)
			and ([$s.volumes[]? | select(.secret.secretName == "app-data") | .name] as $v
				| any($s.containers[].volumeMounts[]?; .mountPath == "/app/config" and .readOnly == true and ([.name] | inside($v))))' \
			>/dev/null 2>&1 && mount="true"
	check_criterion "report-ui mounts Secret app-data read-only at /app/config, no ConfigMap" "$mount" && ((score += 1))

	check_criterion "ConfigMap app-data is deleted" \
		"$("${KCTL[@]}" -n "$ns" get configmap app-data >/dev/null 2>&1 && echo false || echo true)" && ((score += 1))

	local files="false" pod
	if [ "$mount" = "true" ] && [ "$(deploy_rolled_out "$ns" report-ui)" = "true" ]; then
		pod=$(running_pod "$ns" report-ui)
		[ -n "$pod" ] && [ "$("${KCTL[@]}" -n "$ns" exec "$pod" -- cat /app/config/api.token 2>/dev/null)" = "tok-5f2b9c1d7e" ] &&
			"${KCTL[@]}" -n "$ns" exec "$pod" -- grep -qx 'password=R3port-View-99' /app/config/db.conf >/dev/null 2>&1 && files="true"
	fi
	check_criterion "The Pod of report-ui runs with the Secret and shows both files" "$files" && ((score += 1))

	Q6_SCORE=$score
	echo "  Question 6 score: $score / 5"
}

score_q7() {
	print_header "Question 7 | CiliumNetworkPolicy with a Deny Rule (8 points)"
	local score=0 cnp
	cnp=$("${KCTL[@]}" -n edge get ciliumnetworkpolicies.cilium.io egress-guard -o json 2>/dev/null)

	check_criterion "CiliumNetworkPolicy egress-guard exists in edge" \
		"$([ -n "$cnp" ] && echo true || echo false)" && ((score += 1))

	check_criterion "The policy selects all Pods in edge" \
		"$(cnp_check "$cnp" '.spec.endpointSelector != null and (.spec.endpointSelector | empty_sel)')" && ((score += 1))

	# shellcheck disable=SC2016 # jq variables
	check_criterion "egressDeny denies 169.254.169.254 on TCP port 80 only" "$(cnp_check "$cnp" '
		(.spec.egressDeny // []) as $d | ($d | length > 0) and all($d[];
			(cidrs | length > 0) and all(cidrs[]; . == "169.254.169.254/32" or . == "169.254.169.254")
			and ((keys - ["toCIDR", "toCIDRSet", "toPorts"]) | length == 0)
			and (ports | length > 0) and all(ports[]; .port == "80" and .protocol == "TCP"))')" && ((score += 2))

	check_criterion "Egress to kube-dns in kube-system on UDP and TCP port 53 is allowed" "$(cnp_check "$cnp" '
		any((.spec.egress // [])[]; any((.toEndpoints // [])[]; nsof == "kube-system" and lbl("k8s-app") == "kube-dns")
			and (ports | any(.[]; .port == "53" and (.protocol == "UDP" or .protocol == "ANY")))
			and (ports | any(.[]; .port == "53" and (.protocol == "TCP" or .protocol == "ANY"))))')" && ((score += 2))

	check_criterion "Egress to all Pods in edge is allowed" "$(cnp_check "$cnp" '
		any((.spec.egress // [])[]; .toPorts == null and any((.toEndpoints // [])[];
			empty_sel or (nsof == "edge" and ((.matchLabels // {}) | length == 1) and ((.matchExpressions // []) | length == 0))))')" &&
		((score += 1))

	check_criterion "Egress to addresses outside the cluster is allowed" "$(cnp_check "$cnp" '
		any((.spec.egress // [])[]; any((.toEntities // [])[]; . == "world" or . == "all") or any(cidrs[]; . == "0.0.0.0/0"))')" &&
		((score += 1))

	Q7_SCORE=$score
	echo "  Question 7 score: $score / 8"
}

score_q8() {
	print_header "Question 8 | CiliumNetworkPolicy for Ingress (7 points)"
	local score=0 cnp
	cnp=$("${KCTL[@]}" -n ledger get ciliumnetworkpolicies.cilium.io db-ingress -o json 2>/dev/null)

	check_criterion "CiliumNetworkPolicy db-ingress exists in ledger" \
		"$([ -n "$cnp" ] && echo true || echo false)" && ((score += 1))

	# shellcheck disable=SC2016 # jq variables
	check_criterion "The policy selects only the Pods with app=db" "$(cnp_check "$cnp" '
		.spec.endpointSelector as $s | (($s.matchLabels // {}) | length == 1) and ($s | lbl("app")) == "db"
			and (($s.matchExpressions // []) | length == 0)')" && ((score += 1))

	check_criterion "Ingress from app=api in ledger-api (one selector) on TCP 5432 only" "$(cnp_check "$cnp" '
		any((.spec.ingress // [])[]; any((.fromEndpoints // [])[]; nsof == "ledger-api" and lbl("app") == "api")
			and (ports | length > 0) and all(ports[]; .port == "5432" and .protocol == "TCP"))')" && ((score += 2))

	check_criterion "Ingress from the host entity is allowed" "$(cnp_check "$cnp" '
		any((.spec.ingress // [])[]; any((.fromEntities // [])[]; . == "host"))')" && ((score += 1))

	check_criterion "ingressDeny denies all Pods of legacy-zone" "$(cnp_check "$cnp" '
		any((.spec.ingressDeny // [])[]; .toPorts == null and any((.fromEndpoints // [])[];
			nsof == "legacy-zone" and ((.matchLabels // {}) | length == 1) and ((.matchExpressions // []) | length == 0)))')" &&
		((score += 2))

	Q8_SCORE=$score
	echo "  Question 8 score: $score / 7"
}

score_q9() {
	print_header "Question 9 | Falco Rules from Scratch (10 points)"
	local score=0 ns="falco-lab4"
	local r1="Key file read in container" r2="Signal sent in container"
	local time_re='[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?' cid_re='[0-9a-f]{12,64}' pod_re='keystore-[a-z0-9]+-[a-z0-9]+'
	local a1_re="Warning ${time_re},${cid_re},${pod_re},/srv/keys/signing\.key" a2_re="Notice ${time_re},${cid_re},${pod_re},sh( |$)"

	local fpod rules b1 b2
	fpod=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" get pods -l app.kubernetes.io/name=falco \
		--field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
	[ -n "$fpod" ] && rules=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" exec "$fpod" -c falco -- \
		sh -c 'cat /etc/falco/falco_rules.local.yaml /etc/falco/rules.d/* 2>/dev/null' 2>/dev/null)
	b1=$(falco_rule_block "$r1" <<<"$rules")
	b2=$(falco_rule_block "$r2" <<<"$rules")

	check_criterion "Rule '$r1' is loaded with priority WARNING" \
		"$(grep -qiE '^[[:space:]]*priority:[[:space:]]*"?WARNING"?[[:space:]]*$' <<<"$b1" && echo true || echo false)" && ((score += 1))
	check_criterion "The condition of '$r1' filters for containers" \
		"$(falco_condition <<<"$b1" | grep -qE 'container\.id[[:space:]]*!=[[:space:]]*"?host|(^|[^.a-z_])container([^.a-z_]|$)' && echo true || echo false)" &&
		((score += 1))
	check_criterion "Rule '$r2' has priority NOTICE and checks the kill system call" \
		"$(grep -qiE '^[[:space:]]*priority:[[:space:]]*"?NOTICE"?[[:space:]]*$' <<<"$b2" &&
			falco_condition <<<"$b2" | grep -qE '(evt|syscall)\.type[[:space:]]*(==?[[:space:]]*kill([^a-z_]|$)|in[[:space:]]*\([^)]*([^a-z_]|^)kill([^a-z_]|$))' &&
			echo true || echo false)" && ((score += 1))

	# Trigger the rules in the keystore Pod, then read the new alerts.
	local pod logs=""
	pod=$(running_pod "$ns" keystore)
	if [ -n "$pod" ] && [ -n "$fpod" ]; then
		"${KCTL[@]}" -n "$ns" exec "$pod" -- cat /srv/keys/signing.key >/dev/null 2>&1
		"${KCTL[@]}" -n "$ns" exec "$pod" -- cat /etc/hostname >/dev/null 2>&1
		# shellcheck disable=SC2016 # expands in the container
		"${KCTL[@]}" -n "$ns" exec "$pod" -- sh -c 'sleep 30 & kill $!' >/dev/null 2>&1
		sleep 5
		logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --since=60s --tail=-1 2>/dev/null)
	fi

	local fired1="false" fired2="false" narrow="false"
	grep -qE "$a1_re" <<<"$logs" && fired1="true"
	check_criterion "'$r1' fires in format time,container-id,pod,file" "$fired1" && ((score += 2))
	grep -qE "$a2_re" <<<"$logs" && fired2="true"
	check_criterion "'$r2' fires for the shell builtin kill in format time,container-id,pod,process" "$fired2" && ((score += 2))
	[ "$fired1" = "true" ] && ! grep -qE "Warning ${time_re},${cid_re},${pod_re},/etc/hostname" <<<"$logs" && narrow="true"
	check_criterion "'$r1' does not fire for files outside /srv/keys/" "$narrow" && ((score += 1))

	local saved="false" lines all_logs l n1=0 n2=0 found=0
	lines=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/9/alerts.log"; } 2>/dev/null | grep -v '^[[:space:]]*$')
	if [ -n "$lines" ] && [ "$(wc -l <<<"$lines" | tr -d ' ')" = "2" ]; then
		all_logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --tail=-1 2>/dev/null)
		while IFS= read -r l; do
			grep -qE "$a1_re" <<<"$l" && n1=$((n1 + 1))
			grep -qE "$a2_re" <<<"$l" && n2=$((n2 + 1))
			grep -qF -- "$l" <<<"$all_logs" && found=$((found + 1))
		done <<<"$lines"
		[ "$n1" = "1" ] && [ "$n2" = "1" ] && [ "$found" = "2" ] && saved="true"
	fi
	check_criterion "exam/course/9/alerts.log holds one live alert line of each rule" "$saved" && ((score += 2))

	Q9_SCORE=$score
	echo "  Question 9 score: $score / 10"
}

score_q10() {
	print_header "Question 10 | Audit Policy in the Right Order (9 points)"
	local score=0 ns="audit-lab4"
	local policy=/etc/kubernetes/audit/policy.yaml log=/var/log/kubernetes/audit/audit.log

	local saved="false" local_policy node_policy
	local_policy=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/10/policy.yaml"; } 2>/dev/null)
	node_policy=$(node_run "$CP_NODE" "sudo cat $policy 2>/dev/null")
	grep -q RequestReceived <<<"$local_policy" && [ "$local_policy" = "$node_policy" ] && saved="true"
	check_criterion "The fixed policy is in exam/course/10/policy.yaml and on the node at $policy" "$saved" && ((score += 1))

	local args flags_ok="true" f
	args=$(node_run "$CP_NODE" "ps -eo args | grep '^kube-apiserver '")
	for f in --audit-policy-file=$policy --audit-log-path=$log --audit-log-maxbackup=1 --audit-log-maxsize=20; do
		grep -qE -- "$f( |$)" <<<"$args" || flags_ok="false"
	done
	check_criterion "kube-apiserver runs with the four audit flags" "$flags_ok" && ((score += 2))

	# Send requests with a unique name, then read their audit events.
	local tag="q10-$RANDOM$RANDOM"
	"${KCTL[@]}" -n "$ns" create secret generic "$tag" --from-literal=probe="$tag-value" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" get secret "$tag" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" delete secret "$tag" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" create configmap "$tag" --from-literal=probe=cm >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" delete configmap "$tag" >/dev/null 2>&1
	"${KCTL[@]}" -n default create configmap "$tag" --from-literal=probe=cm >/dev/null 2>&1
	"${KCTL[@]}" -n default delete configmap "$tag" >/dev/null 2>&1
	sleep 3
	local events=""
	[ "$flags_ok" = "true" ] && events=$(node_run "$CP_NODE" "sudo grep -a -h -- '$tag' $log | tr -d '\\000'")

	local secrets_ok="false"
	jq -se --arg t "$tag" '[.[] | select(.objectRef.resource == "secrets" and .objectRef.name == $t)]
		| length >= 2 and all(.level == "Metadata" and .requestObject == null and .responseObject == null)' \
		<<<"$events" >/dev/null 2>&1 && ! grep -q -- "$tag-value\|$(printf '%s' "$tag-value" | base64)" <<<"$events" && secrets_ok="true"
	check_criterion "Secret requests in $ns are logged at Metadata level" "$secrets_ok" && ((score += 2))

	local cm_ok="false"
	jq -se --arg t "$tag" --arg ns "$ns" '[.[] | select(.objectRef.resource == "configmaps" and .objectRef.namespace == $ns and .objectRef.name == $t)]
		| (map(.verb) | index("create")) and all(.level == "RequestResponse")
		and any(.verb == "create" and .requestObject != null and .responseObject != null)' \
		<<<"$events" >/dev/null 2>&1 && cm_ok="true"
	check_criterion "Other requests in $ns are logged at RequestResponse level" "$cm_ok" && ((score += 2))

	local other_ok="false"
	[ -n "$events" ] && ! jq -se --arg t "$tag" 'any(.[]; .objectRef.namespace == "default" and .objectRef.name == $t)' \
		<<<"$events" >/dev/null 2>&1 && other_ok="true"
	check_criterion "Requests in other namespaces are not logged" "$other_ok" && ((score += 1))

	# Every entry in the log must follow the new policy. Old entries mean the
	# log was not emptied after the restart.
	local summary clean="false" total bad received
	[ "$flags_ok" = "true" ] && summary=$(node_run "$CP_NODE" "sudo python3 -c '
import json, sys
total = bad = received = 0
with open(sys.argv[1], \"rb\") as f:
    for raw in f:
        raw = raw.replace(b\"\\0\", b\"\").strip()
        if not raw:
            continue
        try:
            e = json.loads(raw)
        except ValueError:
            bad += 1
            continue
        total += 1
        o = e.get(\"objectRef\") or {}
        if e.get(\"stage\") == \"RequestReceived\":
            received += 1
        if o.get(\"resource\") == \"secrets\":
            ok = e.get(\"level\") == \"Metadata\"
        else:
            ok = o.get(\"namespace\") == \"$ns\" and e.get(\"level\") == \"RequestResponse\"
        bad += 0 if ok else 1
print(total, bad, received)
' $log")
	read -r total bad received <<<"$summary"
	[ "${total:-0}" -gt 0 ] && [ "${bad:-1}" = "0" ] && [ "${received:-1}" = "0" ] && clean="true"
	check_criterion "The whole audit log follows the new policy (log emptied after the restart)" "$clean" && ((score += 1))

	Q10_SCORE=$score
	echo "  Question 10 score: $score / 9"
}
