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

# Prints spec.replicas of a Deployment, or nothing if it does not exist.
deploy_replicas() {
	"${KCTL[@]}" -n "$1" get deployment "$2" -o jsonpath='{.spec.replicas}' 2>/dev/null
}

score_q11() {
	print_header "Question 11 | Falco on the Node (7 points)"
	local score=0 ns="shipyard" rule="Read sensitive file untrusted"
	local time_re='([0-9]{4}-[0-9]{2}-[0-9]{2}T)?[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?([+-][0-9]{2}:?[0-9]{2}|Z)?'
	local line_re="${time_re},${ns},(dock|tug)-[a-z0-9]+-[a-z0-9]+,root,/etc/shadow( |$)"

	local rules out_ok="false"
	rules=$(node_run "$WORKER_NODE" 'sudo sh -c "cat /etc/falco/falco_rules.yaml /etc/falco/falco_rules.local.yaml /etc/falco/rules.d/* 2>/dev/null"')
	falco_rule_block "$rule" <<<"$rules" | tr '\n' ' ' |
		grep -qE '%evt\.(time|time\.iso8601|datetime),%k8s\.ns\.name,%k8s\.pod\.name,%user\.name,%fd\.name' && out_ok="true"
	check_criterion "The rule '$rule' on cks-dojo-m02 has the new output" "$out_ok" && ((score += 1))

	local lines l n=0 bad=0 dock=0 tug=0
	lines=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/11/falco.log"; } 2>/dev/null | grep -v '^[[:space:]]*$')
	while IFS= read -r l; do
		[ -n "$l" ] || continue
		n=$((n + 1))
		if grep -qE "$line_re" <<<"$l"; then
			grep -qE ",${ns},dock-" <<<"$l" && dock=1
			grep -qE ",${ns},tug-" <<<"$l" && tug=1
		else
			bad=$((bad + 1))
		fi
	done <<<"$lines"
	check_criterion "exam/course/11/falco.log holds only alerts of $ns in the new format" \
		"$([ "$n" -gt 0 ] && [ "$bad" = 0 ] && echo true || echo false)" && ((score += 2))
	check_criterion "exam/course/11/falco.log has alerts of both Deployments that read /etc/shadow" \
		"$([ "$dock" = 1 ] && [ "$tug" = 1 ] && echo true || echo false)" && ((score += 1))

	local d scaled=0 others="false"
	for d in dock tug; do
		if [ "$(deploy_replicas "$ns" "$d")" = "0" ]; then
			scaled=1
			check_criterion "Deployment $d is scaled to 0 replicas" true && ((score += 1))
		else
			check_criterion "Deployment $d is scaled to 0 replicas" false
		fi
	done
	# Counts only after a scale-down, so the unsolved exam gets no point.
	[ "$scaled" = 1 ] && [ "$(deploy_rolled_out "$ns" crane)" = "true" ] &&
		[ "$(deploy_rolled_out "$ns" pilot)" = "true" ] && others="true"
	check_criterion "Deployments crane and pilot still run" "$others" && ((score += 1))

	Q11_SCORE=$score
	echo "  Question 11 score: $score / 7"
}

# q12_get POD URL: succeeds if the Pod in atrium gets an answer from URL.
q12_get() {
	"${KCTL[@]}" -n atrium exec "$1" -- wget -T 2 -qO- "$2" 2>/dev/null | grep -q .
}

# q12_label DEPLOY: prints the label core-client of the Pod template.
q12_label() {
	"${KCTL[@]}" -n atrium get deployment "$1" -o json 2>/dev/null |
		jq -r '.spec.template.metadata.labels["core-client"] // ""'
}

score_q12() {
	print_header "Question 12 | NetworkPolicy Egress that Must Work (9 points)"
	local score=0 ns="atrium" core="http://core.atrium-core" ext="http://ext.atrium-ext"
	local p1="" p2="" pa=""
	[ "$(deploy_rolled_out "$ns" front-v1)" = "true" ] && p1=$(running_pod "$ns" front-v1)
	[ "$(deploy_rolled_out "$ns" front-v2)" = "true" ] && p2=$(running_pod "$ns" front-v2)
	[ "$(deploy_rolled_out "$ns" admin-tool)" = "true" ] && pa=$(running_pod "$ns" admin-tool)

	local l1="false" l2="false"
	[ -n "$p1" ] && [ "$(q12_label front-v1)" = "api" ] && l1="true"
	check_criterion "The Pods of front-v1 run with the label core-client=api that atrium-core allows" "$l1" &&
		((score += 1))
	[ -n "$p2" ] && [ "$(q12_label front-v2)" = "stream" ] && l2="true"
	check_criterion "The Pods of front-v2 run with the label core-client=stream that atrium-core allows" "$l2" &&
		((score += 1))

	local v1_ok="false" v1_only="false" v2_ok="false" v2_only="false" ns_only="false"
	if [ -n "$p1" ] && q12_get "$p1" "$core:3000"; then
		v1_ok="true"
		! q12_get "$p1" "$core:2000" && ! q12_get "$p1" "$core:4000" && v1_only="true"
	fi
	check_criterion "front-v1 connects to core.atrium-core on port 3000" "$v1_ok" && ((score += 1))
	check_criterion "front-v1 connects to core on port 3000 only (tested 2000 and 4000)" "$v1_only" && ((score += 1))

	if [ -n "$p2" ] && q12_get "$p2" "$core:4000" && q12_get "$p2" "$core:5000"; then
		v2_ok="true"
		! q12_get "$p2" "$core:2000" && ! q12_get "$p2" "$core:3000" && v2_only="true"
	fi
	check_criterion "front-v2 connects to core.atrium-core on ports 4000 and 5000" "$v2_ok" && ((score += 1))
	check_criterion "front-v2 connects to core on ports 4000 and 5000 only (tested 2000 and 3000)" "$v2_only" &&
		((score += 1))

	[ "$v1_ok" = true ] && [ "$v2_ok" = true ] && ! q12_get "$p1" "$ext:3000" && ! q12_get "$p2" "$ext:4000" &&
		ns_only="true"
	check_criterion "front-v1 and front-v2 cannot connect to the same ports in atrium-ext" "$ns_only" && ((score += 1))

	# The next two count only with a policy in atrium, so the unsolved exam gets no point.
	local nps others="false" unchanged="false" base got
	nps=$("${KCTL[@]}" -n "$ns" get networkpolicies -o name 2>/dev/null)
	[ -n "$nps" ] && [ -n "$pa" ] && q12_get "$pa" "$ext:2000" && q12_get "$pa" "$core:2000" && others="true"
	check_criterion "Other Pods in atrium are not affected (admin-tool reaches atrium-ext and atrium-core)" "$others" &&
		((score += 1))
	base=$(sed -n 's/^core=//p' "$LOCAL_EXAM_DIR/12/.baseline" 2>/dev/null)
	got=$("${KCTL[@]}" -n atrium-core get networkpolicies -o json 2>/dev/null |
		jq -cS '[.items[] | {name: .metadata.name, spec}] | sort_by(.name)' 2>/dev/null)
	[ -n "$nps" ] && [ -n "$base" ] && [ -n "$got" ] && [ "$(hash_answer "$got")" = "$base" ] && unchanged="true"
	check_criterion "The NetworkPolicies in atrium-core are unchanged" "$unchanged" && ((score += 1))

	Q12_SCORE=$score
	echo "  Question 12 score: $score / 9"
}

score_q13() {
	print_header "Question 13 | Verify Downloaded Binaries (3 points)"
	local score=0 out
	# shellcheck disable=SC2016 # expands on the node
	out=$(node_run "$CP_NODE" 'cd /opt/cks/downloads 2>/dev/null || exit 0
for b in kube-apiserver kube-controller-manager kube-proxy kube-scheduler kubelet; do
	if [ -e "$b" ]; then echo "$b=$(sudo sha512sum <"$b" | cut -d" " -f1)"; else echo "$b=missing"; fi
done')

	local b deleted=0 keep="false"
	for b in kube-controller-manager kube-proxy; do
		if grep -qx "$b=missing" <<<"$out"; then
			deleted=1
			check_criterion "$b, which does not match its checksum, is deleted" true && ((score += 1))
		else
			check_criterion "$b, which does not match its checksum, is deleted" false
		fi
	done
	[ "$deleted" = 1 ] &&
		grep -qx 'kube-apiserver=c5e47796824ca300774c61da1db8e88f35acbe87bbc3c6aa63041417761441ea172a5547e81c0ac5785b31ede9353902c0f2a0ac843b1583322fd992c14eba0f' <<<"$out" &&
		grep -qx 'kube-scheduler=1501ea1546b70a5fde34020de69d15afea82c6b40c7b7f82f46cdf332d3d2eceaaf17bdb7914cace463506917855d1af52fe626b0afd58d413b8a043f1cbdcdf' <<<"$out" &&
		grep -qx 'kubelet=f6c7ff1d66bab4bb8df027a4702e87536371c7174f582a7d25b263c9b60f6f35aa3f6167c243e3069745ae3441e2938ac04ed12729023d46ae70a4aea5f9785e' <<<"$out" &&
		keep="true"
	check_criterion "The three matching binaries are still there and unchanged" "$keep" && ((score += 1))

	Q13_SCORE=$score
	echo "  Question 13 score: $score / 3"
}

score_q14() {
	print_header "Question 14 | Decode CertificateSigningRequests (6 points)"
	local score=0 dir="$LOCAL_EXAM_DIR/14" want_name want_user want_group got
	want_name=$(sed -n 's/^name=//p' "$dir/.baseline" 2>/dev/null)
	want_user=$(sed -n 's/^user=//p' "$dir/.baseline" 2>/dev/null)
	want_group=$(sed -n 's/^group=//p' "$dir/.baseline" 2>/dev/null)

	local user="false" group="false"
	got=$(read_word "$dir/legacy-agent-user")
	[ -n "$got" ] && [ -n "$want_user" ] && [ "$(hash_answer "$got")" = "$want_user" ] && user="true"
	check_criterion "exam/course/14/legacy-agent-user holds the CN of CSR legacy-agent" "$user" && ((score += 1))
	got=$(read_word "$dir/legacy-agent-group")
	[ -n "$got" ] && [ -n "$want_group" ] && [ "$(hash_answer "$got")" = "$want_group" ] && group="true"
	check_criterion "exam/course/14/legacy-agent-group holds the O of CSR legacy-agent" "$group" && ((score += 1))

	local manifest name name_ok="false" req_ok="false" want_req got_req
	manifest=$("${KCTL[@]}" create --dry-run=client -f "$dir/csr.yaml" -o json 2>/dev/null)
	name=$(jq -r '.metadata.name // empty' <<<"$manifest" 2>/dev/null)
	[ -n "$name" ] && [ -n "$want_name" ] && [ "$(hash_answer "$name")" = "$want_name" ] && name_ok="true"
	check_criterion "exam/course/14/csr.yaml has the CN of request.csr as its name" "$name_ok" && ((score += 1))
	want_req=$({ tr -d '\r\n[:space:]' <"$dir/request.csr"; } 2>/dev/null)
	got_req=$(jq -r '.spec.request // empty | @base64d' <<<"$manifest" 2>/dev/null | tr -d '\r\n[:space:]')
	[ -n "$want_req" ] && [ "$got_req" = "$want_req" ] && req_ok="true"
	check_criterion "exam/course/14/csr.yaml has the content of request.csr in spec.request" "$req_ok" && ((score += 1))

	local obj="false"
	[ "$name_ok" = true ] && "${KCTL[@]}" get csr "$name" -o json 2>/dev/null |
		jq -e --arg r "$want_req" '(.spec.request | @base64d | gsub("\\s"; "")) == $r
			and .spec.signerName == "kubernetes.io/kube-apiserver-client"
			and ((.spec.usages // []) | index("client auth"))' >/dev/null 2>&1 && obj="true"
	check_criterion "The CertificateSigningRequest exists with this request, signer and usage" "$obj" && ((score += 2))

	Q14_SCORE=$score
	echo "  Question 14 score: $score / 6"
}

score_q15() {
	print_header "Question 15 | Read a Secret from etcd (5 points)"
	local score=0 dir="$LOCAL_EXAM_DIR/15" ns="etcd-lab4"

	local want keys="false"
	want=$("${KCTL[@]}" -n "$ns" get secrets -o name 2>/dev/null | sed "s|^secret/|/registry/secrets/$ns/|" | sort -u)
	[ -n "$want" ] && [ "$(read_lines "$dir/keys")" = "$want" ] && keys="true"
	check_criterion "exam/course/15/keys lists the etcd keys of all Secrets in $ns" "$keys" && ((score += 1))

	# etcd stores a Secret as protobuf that starts with "k8s", or encrypted
	# with the prefix "k8s:enc:".
	local f="$dir/etcd-secret" raw="false"
	# The value is binary, so tr and grep run with LC_ALL=C (macOS tr stops on
	# invalid UTF-8).
	if { LC_ALL=C tr -d '\r' <"$f"; } 2>/dev/null | LC_ALL=C grep -aqx "/registry/secrets/$ns/db-root" &&
		LC_ALL=C grep -aq '^k8s' "$f" 2>/dev/null && LC_ALL=C grep -aqE 'k8s:enc:|Secret' "$f" 2>/dev/null; then
		raw="true"
	fi
	check_criterion "exam/course/15/etcd-secret holds the key and the raw value of db-root from etcd" "$raw" &&
		((score += 2))

	local pw="false" got base
	got=$(read_word "$dir/password")
	base=$(sed -n 's/^password=//p' "$dir/.baseline" 2>/dev/null)
	[ -n "$got" ] && [ -n "$base" ] && [ "$(hash_answer "$got")" = "$base" ] && pw="true"
	check_criterion "exam/course/15/password holds the password of db-root" "$pw" && ((score += 2))

	Q15_SCORE=$score
	echo "  Question 15 score: $score / 5"
}

score_q16() {
	print_header "Question 16 | Find the kill System Call (6 points)"
	local score=0 ns="night-shift" d scaled=0 others="false"
	for d in forwarder janitor; do
		if [ "$(deploy_replicas "$ns" "$d")" = "0" ]; then
			scaled=1
			check_criterion "Deployment $d, which calls kill, is scaled to 0 replicas" true && ((score += 2))
		else
			check_criterion "Deployment $d, which calls kill, is scaled to 0 replicas" false
		fi
	done
	# Counts only after a scale-down, so the unsolved exam gets no point.
	[ "$scaled" = 1 ] && [ "$(deploy_rolled_out "$ns" collector)" = "true" ] &&
		[ "$(deploy_rolled_out "$ns" watchdog)" = "true" ] && others="true"
	check_criterion "Deployments collector and watchdog, which do not call kill, still run" "$others" && ((score += 2))

	Q16_SCORE=$score
	echo "  Question 16 score: $score / 6"
}

score_q17() {
	print_header "Question 17 | Restrict Kernel Modules (6 points)"
	local score=0 dir="$LOCAL_EXAM_DIR/17" m

	local out live
	# shellcheck disable=SC2016 # expands on the node
	out=$(node_run "$WORKER_NODE" 'lsmod | tail -n +2 | cut -d" " -f1; echo Q17_CONF
sudo cat /etc/modprobe.d/cks-hardening.conf 2>/dev/null; echo Q17_EFFECTIVE
sudo modprobe -c 2>/dev/null | grep -E "^install (dccp|rds|tipc) "; echo Q17_VENDOR
sudo cat /etc/modprobe.d/10-telco-gateway.conf 2>/dev/null')
	live=$(sed '/^Q17_CONF$/,$d' <<<"$out" | grep -v '^$' | LC_ALL=C sort -u)

	local got base mods="false"
	got=$({ tr -d '\r[:blank:]' <"$dir/loaded-modules"; } 2>/dev/null | grep -v '^$' | LC_ALL=C sort -u)
	base=$(sed -n 's/^modules=//p' "$dir/.baseline" 2>/dev/null)
	if [ -n "$got" ] && [ -n "$live" ]; then
		if [ "$got" = "$live" ] || { [ -n "$base" ] && [ "$(hash_answer "$got")" = "$base" ]; }; then
			mods="true"
		fi
	fi
	check_criterion "exam/course/17/loaded-modules lists the loaded kernel modules of cks-dojo-m02" "$mods" &&
		((score += 1))

	local conf effective vendor bl="true" inst="true" eff="true" keep="false"
	conf=$(sed -n '/^Q17_CONF$/,/^Q17_EFFECTIVE$/p' <<<"$out")
	effective=$(sed -n '/^Q17_EFFECTIVE$/,/^Q17_VENDOR$/p' <<<"$out")
	vendor=$(awk 'f; /^Q17_VENDOR$/ { f = 1 }' <<<"$out")
	for m in dccp rds tipc; do
		grep -qE "^[[:space:]]*blacklist[[:space:]]+${m}[[:space:]]*$" <<<"$conf" || bl="false"
		grep -qE "^[[:space:]]*install[[:space:]]+${m}[[:space:]]+(/usr)?/bin/false[[:space:]]*$" <<<"$conf" || inst="false"
		# modprobe uses the first install line of a module.
		grep -E "^install ${m} " <<<"$effective" | head -n 1 |
			grep -qE "^install ${m} (/usr)?/bin/false[[:space:]]*$" || eff="false"
	done
	check_criterion "/etc/modprobe.d/cks-hardening.conf blacklists dccp, rds and tipc" "$bl" && ((score += 1))
	check_criterion "/etc/modprobe.d/cks-hardening.conf has 'install <module> /bin/false' for the three modules" \
		"$inst" && ((score += 1))
	check_criterion "modprobe runs /bin/false for dccp, rds and tipc (no other file wins)" "$eff" && ((score += 2))
	# Counts only after the fix, so the unsolved exam gets no point.
	[ "$eff" = true ] && grep -qx 'blacklist pcspkr' <<<"$vendor" && grep -qx 'blacklist floppy' <<<"$vendor" &&
		keep="true"
	check_criterion "The other settings in 10-telco-gateway.conf are still there" "$keep" && ((score += 1))

	Q17_SCORE=$score
	echo "  Question 17 score: $score / 6"
}
