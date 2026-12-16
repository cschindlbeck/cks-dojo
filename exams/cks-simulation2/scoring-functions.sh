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
node_sh() {
	minikube ssh -p "$MINIKUBE_PROFILE" -n "$1" -- "$2" 2>/dev/null | tr -d '\r'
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

score_q1() {
	print_header "Question 1 | Block Cloud Metadata Access (8 points)"
	local score=0
	local ns="heron"
	local pols
	pols=$("${KCTL[@]}" -n "$ns" get networkpolicies -o json 2>/dev/null)

	local deny_ok="false"
	jq -e '.items[] | select(.metadata.name == "deny-metadata")
		| select(.spec.podSelector == {} or .spec.podSelector == null)
		| select((.spec.policyTypes // []) == ["Egress"])
		| select([.spec.egress[]? | .to[]? | .ipBlock | select(.cidr == "0.0.0.0/0" and ((.except // []) | index("169.254.169.254/32")))] | length > 0)' \
		<<<"$pols" >/dev/null 2>&1 && deny_ok="true"
	check_criterion "deny-metadata selects all Pods, Egress only, allows 0.0.0.0/0 except 169.254.169.254/32" "$deny_ok" && ((score += 3))

	local allow_ok="false"
	jq -e '.items[] | select(.metadata.name == "allow-metadata")
		| select(.spec.podSelector.matchLabels.role == "metadata-reader")
		| select((.spec.policyTypes // []) | index("Egress"))
		| select([.spec.egress[]? | .to[]? | .ipBlock | select(.cidr == "169.254.169.254/32")] | length > 0)' \
		<<<"$pols" >/dev/null 2>&1 && allow_ok="true"
	check_criterion "allow-metadata allows role=metadata-reader Pods to reach 169.254.169.254/32" "$allow_ok" && ((score += 2))

	# Egress with DNS and to a Service must still work. It counts only with the
	# deny policy in place, because without any policy everything works.
	local egress_works="false"
	grep -q "Welcome to nginx" <<<"$(run_probe "$ns" q1-probe "app=q1-probe" "wget -q -T 5 -O- http://app-svc")" && egress_works="true"
	if check_criterion "Pods in $ns still resolve DNS and reach app-svc" "$egress_works" && [ "$deny_ok" = "true" ]; then
		((score += 1))
	fi

	local ingress_works="false"
	grep -q "Welcome to nginx" <<<"$(run_probe default q1-ingress-probe "app=q1-probe" "wget -q -T 5 -O- http://app-svc.$ns")" && ingress_works="true"
	if check_criterion "Ingress to $ns still works" "$ingress_works" && [ "$deny_ok" = "true" ]; then
		((score += 1))
	fi

	local saved="false"
	grep -q "deny-metadata" "$LOCAL_EXAM_DIR/1/netpol.yaml" 2>/dev/null &&
		grep -q "allow-metadata" "$LOCAL_EXAM_DIR/1/netpol.yaml" && saved="true"
	check_criterion "Both policies saved to exam/course/1/netpol.yaml" "$saved" && ((score += 1))

	Q1_SCORE=$score
	echo "  Question 1 score: $score / 8"
}

score_q2() {
	print_header "Question 2 | Ingress with TLS (7 points)"
	local score=0
	local ns="kestrel"

	local secret_json
	secret_json=$("${KCTL[@]}" -n "$ns" get secret shop-tls -o json 2>/dev/null)
	local secret_ok="false"
	if [ -n "$secret_json" ] && [ -s "$LOCAL_EXAM_DIR/2/tls.crt" ]; then
		local want got
		want=$(base64 <"$LOCAL_EXAM_DIR/2/tls.crt" | tr -d '\n')
		got=$(jq -r 'select(.type == "kubernetes.io/tls") | .data["tls.crt"]' <<<"$secret_json")
		[ -n "$got" ] && [ "$got" = "$want" ] && jq -e '.data["tls.key"] | length > 0' <<<"$secret_json" >/dev/null && secret_ok="true"
	fi
	check_criterion "TLS Secret shop-tls holds the given certificate and a key" "$secret_ok" && ((score += 2))

	local ing
	ing=$("${KCTL[@]}" -n "$ns" get ingress shop -o json 2>/dev/null)

	local rule_ok="false"
	jq -e '[.spec.rules[]? | select(.host == "shop.cks.local") | .http.paths[]?
		| select(.path == "/" and .pathType == "Prefix" and .backend.service.name == "shop-svc" and .backend.service.port.number == 80)]
		| length > 0' <<<"$ing" >/dev/null 2>&1 && rule_ok="true"
	check_criterion "Ingress shop routes shop.cks.local/ to shop-svc:80" "$rule_ok" && ((score += 2))

	local tls_ok="false"
	jq -e '[.spec.tls[]? | select(.secretName == "shop-tls" and ((.hosts // []) | index("shop.cks.local")))] | length > 0' \
		<<<"$ing" >/dev/null 2>&1 && tls_ok="true"
	check_criterion "Ingress shop terminates TLS for shop.cks.local with shop-tls" "$tls_ok" && ((score += 1))

	local redirect_ok="false"
	jq -e '.metadata.annotations["nginx.ingress.kubernetes.io/force-ssl-redirect"] == "true"' <<<"$ing" >/dev/null 2>&1 &&
		redirect_ok="true"
	check_criterion "Ingress shop forces the SSL redirect" "$redirect_ok" && ((score += 1))

	local saved="false"
	grep -q "shop-tls" "$LOCAL_EXAM_DIR/2/ingress.yaml" 2>/dev/null && grep -qE "kind:[[:space:]]*Ingress" "$LOCAL_EXAM_DIR/2/ingress.yaml" && saved="true"
	check_criterion "Ingress saved to exam/course/2/ingress.yaml" "$saved" && ((score += 1))

	Q2_SCORE=$score
	echo "  Question 2 score: $score / 7"
}

# Prints the release checksum of a binary of Question 3.
q3_release_hash() {
	awk -v b="$1" '$2 == b { print $1 }' "$LOCAL_EXAM_DIR/3/release-sha512.txt" 2>/dev/null
}

score_q3() {
	print_header "Question 3 | Quarantine a Tampered Binary (7 points)"
	local score=0 state
	# One line per file: "<dir>/<name> <sha512 or MISSING>", then the owner and
	# mode of the quarantine directory. FILES_OK proves that the node answered.
	# shellcheck disable=SC2016 # Expands on the node, not here.
	state=$(node_sh "$WORKER_NODE" 'for d in binaries quarantine; do for b in kubeadm kubectl kubelet; do
	f=/opt/cks/$d/$b
	if sudo test -f "$f"; then echo "$d/$b $(sudo sha512sum "$f" | cut -d" " -f1)"; else echo "$d/$b MISSING"; fi
done; done
echo "dir $(sudo stat -c "%U %a" /opt/cks/quarantine 2>/dev/null || echo MISSING)"
echo FILES_OK')
	grep -q FILES_OK <<<"$state" && [ -n "$(q3_release_hash kubectl)" ] || state=""

	local moved="false"
	grep -qx 'binaries/kubectl MISSING' <<<"$state" && moved="true"
	check_criterion "The tampered binary kubectl is no longer in /opt/cks/binaries" "$moved" && ((score += 2))

	local qhash quarantined="false"
	qhash=$(sed -n 's|^quarantine/kubectl \([0-9a-f]\{128\}\)$|\1|p' <<<"$state")
	[ -n "$qhash" ] && [ "$qhash" != "$(q3_release_hash kubectl)" ] && quarantined="true"
	check_criterion "/opt/cks/quarantine/kubectl is the tampered binary" "$quarantined" && ((score += 1))

	local dir_ok="false"
	grep -qx 'dir root 700' <<<"$state" && dir_ok="true"
	check_criterion "/opt/cks/quarantine belongs to root and has mode 700" "$dir_ok" && ((score += 1))

	# Counts only after the move, so the unsolved exam gets no point.
	local kept="false" b
	if [ "$moved" = true ]; then
		kept="true"
		for b in kubeadm kubelet; do
			grep -qx "binaries/$b $(q3_release_hash "$b")" <<<"$state" || kept="false"
			grep -qx "quarantine/$b MISSING" <<<"$state" || kept="false"
		done
	fi
	check_criterion "kubeadm and kubelet stay unchanged in /opt/cks/binaries" "$kept" && ((score += 1))

	local lines report="false"
	lines=$({ tr -d '\r' <"$LOCAL_EXAM_DIR/3/quarantine.sha512"; } 2>/dev/null | grep -v '^[[:space:]]*$')
	[ -n "$qhash" ] && [ "$(grep -c . <<<"$lines")" = 1 ] &&
		grep -qE "^$qhash [ *](/opt/cks/quarantine/)?kubectl$" <<<"$lines" && report="true"
	check_criterion "exam/course/3/quarantine.sha512 holds the checksum line of the quarantined binary" "$report" &&
		((score += 2))

	Q3_SCORE=$score
	echo "  Question 3 score: $score / 7"
}

score_q4() {
	print_header "Question 4 | User Certificate with a CSR (8 points)"
	local score=0
	local ns="osprey"

	local csr csr_ok="false"
	csr=$("${KCTL[@]}" get csr jane -o json 2>/dev/null)
	jq -e '.spec.signerName == "kubernetes.io/kube-apiserver-client"
		and ([.status.conditions[]? | select(.type == "Approved" and .status == "True")] | length > 0)
		and (.status.certificate | length > 0)' <<<"$csr" >/dev/null 2>&1 && csr_ok="true"
	check_criterion "CSR jane for kube-apiserver-client is approved and issued" "$csr_ok" && ((score += 2))

	local crt="$LOCAL_EXAM_DIR/4/jane.crt"
	local crt_ok="false"
	if [ "$csr_ok" = "true" ] && [ -s "$crt" ]; then
		local issued
		issued=$(jq -r '.status.certificate' <<<"$csr" | base64 -d 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null)
		[ -n "$issued" ] && [ "$(openssl x509 -in "$crt" -noout -fingerprint -sha256 2>/dev/null)" = "$issued" ] &&
			openssl x509 -in "$crt" -noout -subject 2>/dev/null | grep -qE "CN ?= ?jane$" && crt_ok="true"
	fi
	check_criterion "exam/course/4/jane.crt is the issued certificate for CN jane" "$crt_ok" && ((score += 1))

	local reads="false"
	[ "$(can_i jane get pods -n "$ns")" = "yes" ] && [ "$(can_i jane list pods -n "$ns")" = "yes" ] && [ "$(can_i jane watch pods -n "$ns")" = "yes" ] && reads="true"
	check_criterion "jane can get, list and watch Pods in $ns" "$reads" && ((score += 1))

	local scoped="false"
	[ "$(can_i jane delete pods -n "$ns")" = "no" ] && [ "$(can_i jane get secrets -n "$ns")" = "no" ] &&
		[ "$(can_i jane list pods -n default)" = "no" ] && scoped="true"
	if check_criterion "jane cannot change Pods, read Secrets, or read Pods elsewhere" "$scoped" && [ "$reads" = "true" ]; then
		((score += 1))
	fi

	local kc="$LOCAL_EXAM_DIR/4/jane.kubeconfig"
	local whoami="" kc_ok="false"
	if [ -s "$kc" ]; then
		whoami=$(kubectl --kubeconfig "$kc" auth whoami -o jsonpath='{.status.userInfo.username}' --request-timeout=10s 2>/dev/null)
		[ "$whoami" = "jane" ] && kubectl --kubeconfig "$kc" -n "$ns" get pods --request-timeout=10s >/dev/null 2>&1 && kc_ok="true"
	fi
	check_criterion "jane.kubeconfig authenticates as jane and lists Pods in $ns" "$kc_ok" && ((score += 3))

	Q4_SCORE=$score
	echo "  Question 4 score: $score / 8"
}

score_q5() {
	print_header "Question 5 | Bound ServiceAccount Token (7 points)"
	local score=0
	local ns="puffin"

	local spec
	spec=$("${KCTL[@]}" -n "$ns" get deploy vault-agent -o json 2>/dev/null | jq '.spec.template.spec' 2>/dev/null)

	local no_automount="false"
	jq -e '.automountServiceAccountToken == false' <<<"$spec" >/dev/null 2>&1 && no_automount="true"
	check_criterion "automountServiceAccountToken is false in the Pod template" "$no_automount" && ((score += 1))

	local projected="false"
	jq -e '[.volumes[]? as $v | $v.projected.sources[]?.serviceAccountToken
		| select(.audience == "vault" and .expirationSeconds == 3600 and .path == "vault-token") | $v.name] as $names
		| [.containers[].volumeMounts[]? | select(.mountPath == "/var/run/secrets/vault" and .readOnly == true and (.name as $n | $names | index($n)))]
		| length > 0' <<<"$spec" >/dev/null 2>&1 && projected="true"
	check_criterion "Projected token (audience vault, 3600s) mounted read-only at /var/run/secrets/vault" "$projected" && ((score += 2))

	local pod
	pod=$(running_pod "$ns" vault-agent)
	local files_ok="false" token=""
	if [ -n "$pod" ]; then
		token=$("${KCTL[@]}" -n "$ns" exec "$pod" -- cat /var/run/secrets/vault/vault-token 2>/dev/null)
		[ -n "$token" ] && "${KCTL[@]}" -n "$ns" exec "$pod" -- true >/dev/null 2>&1 &&
			! "${KCTL[@]}" -n "$ns" exec "$pod" -- test -e /var/run/secrets/kubernetes.io/serviceaccount/token >/dev/null 2>&1 &&
			files_ok="true"
	fi
	check_criterion "Running Pod has the Vault token and no default token" "$files_ok" && ((score += 2))

	# A TokenReview with the audience vault proves the token is a bound token
	# of the ServiceAccount vault-agent for exactly this audience.
	local review_ok="false"
	if [ -n "$token" ]; then
		local review
		review=$(jq -n --arg t "$token" '{apiVersion:"authentication.k8s.io/v1",kind:"TokenReview",spec:{token:$t,audiences:["vault"]}}' |
			"${KCTL[@]}" create -o json -f - 2>/dev/null)
		jq -e '.status.authenticated == true and .status.user.username == "system:serviceaccount:puffin:vault-agent"
			and (.status.audiences | index("vault"))' <<<"$review" >/dev/null 2>&1 && review_ok="true"
	fi
	check_criterion "The token is valid for audience vault as vault-agent" "$review_ok" && ((score += 2))

	Q5_SCORE=$score
	echo "  Question 5 score: $score / 7"
}

score_q6() {
	print_header "Question 6 | RBAC Privilege Escalation (7 points)"
	local score=0
	local ns="magpie"
	local sa="system:serviceaccount:${ns}:app-manager"

	local deploys="true" v
	for v in get list create update patch delete; do
		[ "$(can_i "$sa" "$v" deployments.apps -n "$ns")" = "yes" ] || deploys="false"
	done
	local pods="false"
	[ "$(can_i "$sa" list pods -n "$ns")" = "yes" ] && [ "$(can_i "$sa" watch pods -n "$ns")" = "yes" ] && pods="true"
	local keeps="false"
	[ "$deploys" = "true" ] && [ "$pods" = "true" ] && keeps="true"

	# The "cannot" checks count only while the needed access is still there,
	# so deleting the Role does not earn them.
	local no_secrets="false"
	[ "$(can_i "$sa" get secrets -n "$ns")" = "no" ] && [ "$(can_i "$sa" list secrets -n "$ns")" = "no" ] && no_secrets="true"
	if check_criterion "app-manager cannot read Secrets" "$no_secrets" && [ "$keeps" = "true" ]; then
		((score += 1))
	fi

	local no_exec="false"
	[ "$(can_i "$sa" create pods --subresource=exec -n "$ns")" = "no" ] &&
		[ "$(can_i "$sa" get pods --subresource=exec -n "$ns")" = "no" ] && no_exec="true"
	if check_criterion "app-manager cannot exec into Pods" "$no_exec" && [ "$keeps" = "true" ]; then
		((score += 1))
	fi

	local no_rbac="true"
	for v in create update patch bind escalate; do
		[ "$(can_i "$sa" "$v" roles.rbac.authorization.k8s.io -n "$ns")" = "no" ] || no_rbac="false"
		[ "$(can_i "$sa" "$v" rolebindings.rbac.authorization.k8s.io -n "$ns")" = "no" ] || no_rbac="false"
	done
	if check_criterion "app-manager cannot create or change Roles and RoleBindings" "$no_rbac" && [ "$keeps" = "true" ]; then
		((score += 2))
	fi

	# The seeded Role already allows this, so it counts only after the fix.
	local fixed="false"
	[ "$no_secrets" = "true" ] && [ "$no_exec" = "true" ] && [ "$no_rbac" = "true" ] && fixed="true"
	if check_criterion "app-manager can still manage deployments and read Pods in $ns" "$keeps" && [ "$fixed" = "true" ]; then
		((score += 2))
	fi

	local same_binding="false"
	[ "$("${KCTL[@]}" -n "$ns" get rolebindings -o name 2>/dev/null)" = "rolebinding.rbac.authorization.k8s.io/app-manager" ] &&
		[ "$("${KCTL[@]}" -n "$ns" get rolebinding app-manager -o jsonpath='{.roleRef.kind}/{.roleRef.name}' 2>/dev/null)" = "Role/app-manager" ] &&
		same_binding="true"
	if check_criterion "The RoleBinding app-manager is unchanged and no new bindings exist" "$same_binding" &&
		[ "$keeps" = "true" ] && [ "$fixed" = "true" ]; then
		((score += 1))
	fi

	Q6_SCORE=$score
	echo "  Question 6 score: $score / 7"
}

score_q7() {
	print_header "Question 7 | SUID Binary and File Permissions (8 points)"
	local score=0

	local suid
	suid=$(node_sh "$WORKER_NODE" "sudo find /usr/local -xdev -perm -4000 -type f; echo FIND_OK")
	local suid_gone="false"
	grep -q FIND_OK <<<"$suid" && [ "$(grep -vc FIND_OK <<<"$suid")" = "0" ] && suid_gone="true"
	check_criterion "No SUID file is left below /usr/local" "$suid_gone" && ((score += 3))

	local named="false"
	[ "$(read_word "$LOCAL_EXAM_DIR/7/suid.txt")" = "/usr/local/sbin/sys-health" ] && named="true"
	check_criterion "Path saved to exam/course/7/suid.txt" "$named" && ((score += 1))

	local mode
	mode=$(node_sh "$WORKER_NODE" "sudo stat -c '%a %U' /var/lib/kubelet/config.yaml")
	local mode_ok="false"
	[ "$mode" = "600 root" ] && mode_ok="true"
	check_criterion "kubelet config has mode 600 and owner root" "$mode_ok" && ((score += 3))

	local active="false"
	[ "$(node_sh "$WORKER_NODE" "systemctl is-active kubelet")" = "active" ] && active="true"
	if check_criterion "kubelet is still active" "$active" && [ "$mode_ok" = "true" ]; then
		((score += 1))
	fi

	Q7_SCORE=$score
	echo "  Question 7 score: $score / 8"
}

score_q8() {
	print_header "Question 8 | Host User Accounts (7 points)"
	local score=0

	local uid0
	uid0=$(node_sh "$WORKER_NODE" "getent passwd | awk -F: '\$3 == 0 {print \$1}'; echo PW_OK")
	local only_root="false"
	grep -q PW_OK <<<"$uid0" && [ "$(grep -v PW_OK <<<"$uid0")" = "root" ] && only_root="true"
	check_criterion "root is the only account with UID 0" "$only_root" && ((score += 3))

	local named="false"
	[ "$(read_word "$LOCAL_EXAM_DIR/8/account.txt")" = "sysbackup" ] && named="true"
	check_criterion "Account name saved to exam/course/8/account.txt" "$named" && ((score += 1))

	local sudo_out
	sudo_out=$(node_sh "$WORKER_NODE" "getent passwd ci-agent >/dev/null && echo CI_EXISTS; sudo -l -U ci-agent 2>&1")
	local no_sudo="false"
	grep -q CI_EXISTS <<<"$sudo_out" && grep -q "not allowed to run sudo" <<<"$sudo_out" && no_sudo="true"
	check_criterion "ci-agent has no sudo rights" "$no_sudo" && ((score += 2))

	local kept="false"
	grep -q CI_EXISTS <<<"$sudo_out" && [ "$no_sudo" = "true" ] && kept="true"
	check_criterion "The account ci-agent still exists" "$kept" && ((score += 1))

	Q8_SCORE=$score
	echo "  Question 8 score: $score / 7"
}

score_q9() {
	print_header "Question 9 | Comply with the Restricted Pod Security Standard (9 points)"
	local score=0
	local ns="egret"

	local enforce
	enforce=$("${KCTL[@]}" get ns "$ns" -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>/dev/null)
	local labels_ok="false"
	[ "$enforce" = "restricted" ] && labels_ok="true"

	local deploy
	deploy=$("${KCTL[@]}" -n "$ns" get deploy legacy-api -o json 2>/dev/null)
	local same_app="false"
	jq -e '.spec.template.spec.containers[0] | .image == "busybox:1.36" and .command == ["sleep", "3600"]' \
		<<<"$deploy" >/dev/null 2>&1 && same_app="true"

	local available="false"
	[ "$labels_ok" = "true" ] && [ "$same_app" = "true" ] &&
		jq -e '.status.availableReplicas == 2' <<<"$deploy" >/dev/null 2>&1 && available="true"
	check_criterion "Both replicas of legacy-api run, same image and command" "$available" && ((score += 4))
	# The seeded namespace already enforces restricted, so this counts only
	# when the Pods run.
	if check_criterion "$ns still enforces restricted" "$labels_ok" && [ "$available" = "true" ]; then
		((score += 1))
	fi

	local no_hostpath="false"
	[ -n "$deploy" ] && jq -e '[.spec.template.spec.volumes[]? | select(.hostPath)] | length == 0' <<<"$deploy" >/dev/null 2>&1 &&
		no_hostpath="true"
	if check_criterion "No hostPath volume is left" "$no_hostpath" && [ "$available" = "true" ]; then
		((score += 1))
	fi

	local pod uid=""
	pod=$(running_pod "$ns" legacy-api)
	[ -n "$pod" ] && uid=$("${KCTL[@]}" -n "$ns" exec "$pod" -- id -u 2>/dev/null | tr -d '\r')
	check_criterion "The container runs as UID 1000" "$([ "$uid" = "1000" ] && echo true || echo false)" && ((score += 2))

	local saved="false"
	"${KCTL[@]}" create --dry-run=client -o json -f "$LOCAL_EXAM_DIR/9/legacy-api.yaml" 2>/dev/null |
		jq -e '.kind == "Deployment" and .metadata.name == "legacy-api"' >/dev/null 2>&1 && saved="true"
	check_criterion "Manifest saved to exam/course/9/legacy-api.yaml" "$saved" && ((score += 1))

	Q9_SCORE=$score
	echo "  Question 9 score: $score / 9"
}

score_q10() {
	print_header "Question 10 | Container Capabilities (8 points)"
	local score=0
	local ns="wren"

	local sc
	sc=$("${KCTL[@]}" -n "$ns" get deploy edge-proxy -o json 2>/dev/null | jq '.spec.template.spec.containers[0].securityContext // {}' 2>/dev/null)

	local not_priv="false"
	[ -n "$sc" ] && jq -e '.privileged != true and .allowPrivilegeEscalation == false' <<<"$sc" >/dev/null 2>&1 && not_priv="true"
	check_criterion "Not privileged and allowPrivilegeEscalation is false" "$not_priv" && ((score += 2))

	local drop_all="false"
	jq -e '(.capabilities.drop // []) | index("ALL")' <<<"$sc" >/dev/null 2>&1 && drop_all="true"
	check_criterion "capabilities.drop contains ALL" "$drop_all" && ((score += 1))

	# nginx needs CHOWN, SETUID and SETGID. Some file and bind capabilities are
	# harmless extras, anything else is too much.
	local minimal="false"
	jq -e '(.capabilities.add // []) | map(ascii_upcase | ltrimstr("CAP_"))
		| all(IN("CHOWN", "SETUID", "SETGID", "NET_BIND_SERVICE", "DAC_OVERRIDE", "FOWNER"))' <<<"$sc" >/dev/null 2>&1 &&
		[ "$drop_all" = "true" ] && minimal="true"
	check_criterion "Only capabilities that nginx needs are added" "$minimal" && ((score += 2))

	local pod serves="false"
	pod=$(running_pod "$ns" edge-proxy)
	[ -n "$pod" ] && grep -qi "welcome to nginx" <<<"$("${KCTL[@]}" -n "$ns" exec "$pod" -- wget -q -T 5 -O- http://127.0.0.1/ 2>/dev/null)" &&
		serves="true"
	# The seeded Pod already serves, so this counts only after the hardening.
	if check_criterion "nginx serves its start page" "$serves" && [ "$not_priv" = "true" ] && [ "$minimal" = "true" ]; then
		((score += 3))
	fi

	Q10_SCORE=$score
	echo "  Question 10 score: $score / 8"
}

score_q11() {
	print_header "Question 11 | Secret Access with resourceNames (7 points)"
	local score=0
	local ns="robin"
	local sa="system:serviceaccount:${ns}:token-reader"

	local named="false"
	"${KCTL[@]}" -n "$ns" get role token-reader >/dev/null 2>&1 &&
		[ "$("${KCTL[@]}" -n "$ns" get rolebinding token-reader -o jsonpath='{.roleRef.name}' 2>/dev/null)" = "token-reader" ] && named="true"
	check_criterion "Role token-reader and RoleBinding token-reader exist" "$named" && ((score += 1))

	local can_get="false"
	[ "$(can_i "$sa" get secret/app-token -n "$ns")" = "yes" ] && can_get="true"
	check_criterion "token-reader can get Secret app-token" "$can_get" && ((score += 2))

	local scoped="false"
	[ "$(can_i "$sa" get secret/db-root -n "$ns")" = "no" ] && [ "$(can_i "$sa" get secret/tls-key -n "$ns")" = "no" ] &&
		[ "$(can_i "$sa" list secrets -n "$ns")" = "no" ] && [ "$(can_i "$sa" watch secrets -n "$ns")" = "no" ] && scoped="true"
	if check_criterion "token-reader cannot get other Secrets or list and watch Secrets" "$scoped" && [ "$can_get" = "true" ]; then
		((score += 2))
	fi

	local immutable data_ok="false"
	immutable=$("${KCTL[@]}" -n "$ns" get secret app-token -o jsonpath='{.immutable}' 2>/dev/null)
	[ "$("${KCTL[@]}" -n "$ns" get secret app-token -o jsonpath='{.data.token}' 2>/dev/null | base64 -d 2>/dev/null)" = "tk-8f3a1c9e7b" ] &&
		data_ok="true"
	check_criterion "Secret app-token is immutable with unchanged data" \
		"$([ "$immutable" = "true" ] && [ "$data_ok" = "true" ] && echo true || echo false)" && ((score += 2))

	Q11_SCORE=$score
	echo "  Question 11 score: $score / 7"
}

score_q12() {
	print_header "Question 12 | Find Pods that Violate the Baseline Standard (8 points)"
	local score=0
	local ns="pelican"

	local enforce
	enforce=$("${KCTL[@]}" get ns "$ns" -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>/dev/null)
	check_criterion "$ns enforces baseline" "$([ "$enforce" = "baseline" ] && echo true || echo false)" && ((score += 2))

	local pods
	pods=$("${KCTL[@]}" -n "$ns" get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
	local gone="true" p
	for p in monitor debugger log-shipper metrics; do
		grep -qx "$p" <<<"$pods" && gone="false"
	done
	check_criterion "The violating Pods are deleted" "$gone" && ((score += 2))

	local kept="true"
	for p in web cache; do
		[ "$(pod_ready "$ns" "$p")" = "true" ] || kept="false"
	done
	if check_criterion "The compliant Pods web and cache still run" "$kept" && [ "$gone" = "true" ]; then
		((score += 1))
	fi

	local listed="false"
	[ "$(read_lines "$LOCAL_EXAM_DIR/12/violations.txt" | tr '\n' ' ')" = "debugger log-shipper metrics monitor " ] && listed="true"
	check_criterion "exam/course/12/violations.txt lists exactly the violating Pods" "$listed" && ((score += 3))

	Q12_SCORE=$score
	echo "  Question 12 score: $score / 8"
}

score_q13() {
	print_header "Question 13 | Pin an Image by Digest (7 points)"
	local score=0
	local ns="finch"

	local image digest=""
	image=$("${KCTL[@]}" -n "$ns" get deploy pinned-web -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
	if [[ "$image" =~ ^(docker\.io/)?(library/)?nginx@(sha256:[0-9a-f]{64})$ ]]; then
		digest="${BASH_REMATCH[3]}"
	fi
	check_criterion "pinned-web uses nginx@sha256:<digest>" "$([ -n "$digest" ] && echo true || echo false)" && ((score += 2))

	# The digests that the nodes know for the tag nginx:1.25-alpine.
	local known
	known=$(for node in "$MINIKUBE_PROFILE" "$WORKER_NODE"; do
		node_sh "$node" "sudo crictl inspecti -o json docker.io/library/nginx:1.25-alpine 2>/dev/null"
	done | jq -r '.status.repoDigests[]? | sub(".*@"; "")' 2>/dev/null | sort -u)
	local matches="false"
	[ -n "$digest" ] && grep -qx "$digest" <<<"$known" && matches="true"
	check_criterion "The digest belongs to nginx:1.25-alpine" "$matches" && ((score += 2))

	local pod running="false"
	pod=$(running_pod "$ns" pinned-web)
	[ -n "$pod" ] && [ -n "$digest" ] &&
		[ "$("${KCTL[@]}" -n "$ns" get pod "$pod" -o jsonpath='{.spec.containers[0].image}' 2>/dev/null)" = "$image" ] &&
		[ "$("${KCTL[@]}" -n "$ns" get pod "$pod" -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null)" = "true" ] && running="true"
	check_criterion "A pinned-web Pod with the digest image is Running" "$running" && ((score += 2))

	local saved="false"
	[ -n "$digest" ] && [ "$(read_word "$LOCAL_EXAM_DIR/13/digest.txt")" = "$digest" ] && saved="true"
	check_criterion "Digest saved to exam/course/13/digest.txt" "$saved" && ((score += 1))

	Q13_SCORE=$score
	echo "  Question 13 score: $score / 7"
}

score_q14() {
	print_header "Question 14 | Scan Running Workloads (9 points)"
	local score=0
	local ns="plover"

	local report="$LOCAL_EXAM_DIR/14/httpd-report.json"
	local report_ok="false"
	jq -e '.ArtifactName == "httpd:2.4.39" and ([.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL")] | length > 0)' \
		"$report" >/dev/null 2>&1 && report_ok="true"
	check_criterion "trivy report for httpd:2.4.39 saved with CRITICAL findings" "$report_ok" && ((score += 2))

	local d stopped="true"
	for d in web-legacy proxy-old; do
		local r
		r=$("${KCTL[@]}" -n "$ns" get deploy "$d" -o jsonpath='{.spec.replicas}' 2>/dev/null)
		if check_criterion "$d is scaled to 0" "$([ "$r" = "0" ] && echo true || echo false)"; then
			((score += 2))
		else
			stopped="false"
		fi
	done

	local clean_runs="false"
	[ "$("${KCTL[@]}" -n "$ns" get deploy sidecar -o jsonpath='{.status.availableReplicas}' 2>/dev/null)" = "1" ] && clean_runs="true"
	if check_criterion "sidecar still runs" "$clean_runs" && [ "$stopped" = "true" ]; then
		((score += 2))
	fi

	local listed="false"
	[ "$(read_lines "$LOCAL_EXAM_DIR/14/vulnerable.txt" | tr '\n' ' ')" = "proxy-old web-legacy " ] && listed="true"
	check_criterion "exam/course/14/vulnerable.txt lists the scaled Deployments" "$listed" && ((score += 1))

	Q14_SCORE=$score
	echo "  Question 14 score: $score / 9"
}

score_q15() {
	print_header "Question 15 | Deny the latest Tag (8 points)"
	local score=0
	local ns="starling"
	local digest_image="nginx@sha256:0000000000000000000000000000000000000000000000000000000000000000"

	check_criterion "ValidatingAdmissionPolicy deny-latest-tag exists" \
		"$(ok "${KCTL[@]}" get validatingadmissionpolicy deny-latest-tag)" && ((score += 1))

	local binding_ok="false"
	"${KCTL[@]}" get validatingadmissionpolicybinding deny-latest-tag-binding -o json 2>/dev/null |
		jq -e '.spec.policyName == "deny-latest-tag" and (.spec.validationActions | index("Deny"))' >/dev/null 2>&1 &&
		binding_ok="true"
	check_criterion "Binding deny-latest-tag-binding denies with that policy" "$binding_ok" && ((score += 1))

	# Server-side dry-run runs admission, so nothing is created.
	# Output captured before grepping: run-scoring.sh sets pipefail, and the
	# non-zero exit of a denied request would hide the match.
	q15_denied() {
		local out
		out=$("${KCTL[@]}" -n "$1" create --dry-run=server -f - 2>&1)
		grep -qi "ValidatingAdmissionPolicy" <<<"$out"
	}
	q15_pod_yaml() { # main image, optional init image
		local init=""
		[ -n "${2:-}" ] && init="  initContainers: [{name: init, image: \"$2\", command: [\"true\"]}]"
		printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: q15-probe}\nspec:\n  containers: [{name: app, image: "%s"}]\n%s\n' "$1" "$init"
	}

	local untagged="false" latest="false" init_latest="false"
	q15_pod_yaml nginx | q15_denied "$ns" && untagged="true"
	check_criterion "An image without tag is denied in $ns" "$untagged" && ((score += 1))
	q15_pod_yaml nginx:latest | q15_denied "$ns" && latest="true"
	check_criterion "An image with tag latest is denied in $ns" "$latest" && ((score += 1))
	q15_pod_yaml nginx:1.25-alpine busybox:latest | q15_denied "$ns" && init_latest="true"
	check_criterion "An init container with tag latest is denied in $ns" "$init_latest" && ((score += 1))

	# The allow checks count only when the policy denies something.
	local denies="false"
	[ "$untagged" = "true" ] || [ "$latest" = "true" ] && denies="true"

	local tagged_ok="false" digest_ok="false" other_ok="false"
	q15_pod_yaml nginx:1.25-alpine | "${KCTL[@]}" -n "$ns" create --dry-run=server -f - >/dev/null 2>&1 && tagged_ok="true"
	if check_criterion "An image with a version tag is allowed in $ns" "$tagged_ok" && [ "$denies" = "true" ]; then
		((score += 1))
	fi
	q15_pod_yaml "$digest_image" | "${KCTL[@]}" -n "$ns" create --dry-run=server -f - >/dev/null 2>&1 && digest_ok="true"
	if check_criterion "An image with a digest is allowed in $ns" "$digest_ok" && [ "$denies" = "true" ]; then
		((score += 1))
	fi
	q15_pod_yaml nginx:latest | "${KCTL[@]}" -n default create --dry-run=server -f - >/dev/null 2>&1 && other_ok="true"
	if check_criterion "Other namespaces are not affected" "$other_ok" && [ "$denies" = "true" ]; then
		((score += 1))
	fi

	Q15_SCORE=$score
	echo "  Question 15 score: $score / 8"
}

score_q16() {
	print_header "Question 16 | Scan an SBOM (7 points)"
	local score=0
	local sbom="$LOCAL_EXAM_DIR/16/nginx.cdx.json"
	local scan="$LOCAL_EXAM_DIR/16/sbom-scan.json"

	local sbom_ok="false"
	jq -e '.bomFormat == "CycloneDX" and (.metadata.component.name | test("nginx:1\\.25-alpine"))' "$sbom" >/dev/null 2>&1 &&
		sbom_ok="true"
	check_criterion "CycloneDX SBOM of nginx:1.25-alpine saved" "$sbom_ok" && ((score += 2))

	local scan_ok="false"
	jq -e '.ArtifactType == "cyclonedx" and (.Results | type == "array")' "$scan" >/dev/null 2>&1 && scan_ok="true"
	check_criterion "trivy JSON report of the SBOM scan saved" "$scan_ok" && ((score += 2))

	local expected="" answer
	[ "$scan_ok" = "true" ] && expected=$(jq -r '.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL") | .PkgName' "$scan" | sort -u)
	answer=$(read_lines "$LOCAL_EXAM_DIR/16/critical-packages.txt")
	local listed="false"
	# An empty list is only right if the report has no CRITICAL finding.
	[ "$scan_ok" = "true" ] && [ -f "$LOCAL_EXAM_DIR/16/critical-packages.txt" ] && [ "$answer" = "$expected" ] && listed="true"
	check_criterion "exam/course/16/critical-packages.txt matches the CRITICAL packages of the report" "$listed" && ((score += 3))

	Q16_SCORE=$score
	echo "  Question 16 score: $score / 7"
}

score_q17() {
	print_header "Question 17 | Audit Policy (9 points)"
	local score=0
	local ns="raven"
	local log=/var/log/kubernetes/audit/audit.log

	local saved="false"
	grep -qE "kind:[[:space:]]*Policy" "$LOCAL_EXAM_DIR/17/policy.yaml" 2>/dev/null && saved="true"
	check_criterion "Policy saved to exam/course/17/policy.yaml" "$saved" && ((score += 1))

	check_criterion "Policy present on the control-plane node" \
		"$([ "$(node_sh "$MINIKUBE_PROFILE" "sudo test -s /etc/kubernetes/audit/policy.yaml && echo yes")" = "yes" ] && echo true || echo false)" &&
		((score += 1))

	local args flags_ok="true" f
	args=$(node_sh "$MINIKUBE_PROFILE" "ps -eo args | grep '^kube-apiserver '")
	for f in --audit-policy-file=/etc/kubernetes/audit/policy.yaml --audit-log-path=$log \
		--audit-log-maxbackup=2 --audit-log-maxsize=50; do
		grep -qE -- "$f( |$)" <<<"$args" || flags_ok="false"
	done
	check_criterion "kube-apiserver runs with the four audit flags" "$flags_ok" && ((score += 2))

	# Send requests with a unique name, then read their audit events.
	local tag="q17-$RANDOM$RANDOM"
	"${KCTL[@]}" -n "$ns" create secret generic "$tag" --from-literal=probe="$tag-value" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" get secret "$tag" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" delete secret "$tag" >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" run "$tag" --image=registry.k8s.io/pause:3.10 --restart=Never >/dev/null 2>&1
	"${KCTL[@]}" -n "$ns" delete pod "$tag" --grace-period=0 --force >/dev/null 2>&1
	sleep 3
	local events=""
	[ "$flags_ok" = "true" ] && events=$(node_sh "$MINIKUBE_PROFILE" "sudo grep -h -- '$tag' $log")

	local secrets_ok="false"
	jq -se --arg t "$tag" '[.[] | select(.objectRef.resource == "secrets" and .objectRef.name == $t)]
		| length >= 2 and all(.level == "Metadata" and .requestObject == null and .responseObject == null)' \
		<<<"$events" >/dev/null 2>&1 && ! grep -q -- "$tag-value\|$(printf '%s' "$tag-value" | base64)" <<<"$events" && secrets_ok="true"
	check_criterion "Secret requests are logged at Metadata level without data" "$secrets_ok" && ((score += 2))

	local pods_ok="false"
	jq -se --arg t "$tag" '[.[] | select(.objectRef.resource == "pods" and .objectRef.subresource == null
		and (.verb == "create" or .verb == "delete") and .stage == "ResponseComplete")]
		| (map(.verb) | index("create") and index("delete")) and all(.level == "RequestResponse" and .responseObject != null)' \
		<<<"$events" >/dev/null 2>&1 && pods_ok="true"
	check_criterion "Pod create and delete in $ns are logged at RequestResponse level" "$pods_ok" && ((score += 2))

	local no_received="false"
	[ -n "$events" ] && jq -se 'length > 0 and all(.stage != "RequestReceived")' <<<"$events" >/dev/null 2>&1 && no_received="true"
	check_criterion "The stage RequestReceived is not logged" "$no_received" && ((score += 1))

	Q17_SCORE=$score
	echo "  Question 17 score: $score / 9"
}

score_q18() {
	print_header "Question 18 | Falco Custom Rule (8 points)"
	local score=0

	local logs
	logs=$("${KCTL[@]}" -n "$FALCO_NAMESPACE" logs -l app.kubernetes.io/name=falco -c falco --tail=-1 2>/dev/null)
	local alerts
	alerts=$(grep "Package manager run in container" <<<"$logs")

	local fired="false"
	[ -n "$alerts" ] && fired="true"
	check_criterion "Falco logs alerts of the custom rule" "$fired" && ((score += 3))

	local fields_ok="false"
	grep -qiE "Warning.*container=api image=[^ ]*alpine cmd=apk" <<<"$alerts" && fields_ok="true"
	check_criterion "The alert has priority Warning and the requested output fields" "$fields_ok" && ((score += 2))

	local evidence="false" line
	line=$(grep -m1 "Package manager run in container" "$LOCAL_EXAM_DIR/18/alert.txt" 2>/dev/null | tr -d '\r')
	[ -n "$line" ] && grep -qF -- "$line" <<<"$logs" && evidence="true"
	check_criterion "A live alert line is saved to exam/course/18/alert.txt" "$evidence" && ((score += 2))

	local named="false"
	[ "$(read_word "$LOCAL_EXAM_DIR/18/deployment.txt")" = "shop-api" ] && named="true"
	check_criterion "Deployment name saved to exam/course/18/deployment.txt" "$named" && ((score += 1))

	Q18_SCORE=$score
	echo "  Question 18 score: $score / 8"
}

score_q19() {
	print_header "Question 19 | Investigate the Audit Log (7 points)"
	local score=0
	local ns="stork"

	local named="false"
	[ "$(read_word "$LOCAL_EXAM_DIR/19/user.txt")" = "dev-intern" ] && named="true"
	check_criterion "User saved to exam/course/19/user.txt" "$named" && ((score += 2))

	local revoked="false"
	! "${KCTL[@]}" -n "$ns" get rolebinding intern-access >/dev/null 2>&1 &&
		[ "$(can_i dev-intern delete secrets -n "$ns")" = "no" ] && [ "$(can_i dev-intern list pods -n "$ns")" = "no" ] && revoked="true"
	check_criterion "dev-intern has no access to $ns anymore" "$revoked" && ((score += 3))

	local others="false"
	"${KCTL[@]}" -n "$ns" get rolebinding ops-admin contractor-view >/dev/null 2>&1 &&
		[ "$(can_i ops-lead delete secrets -n "$ns")" = "yes" ] && [ "$(can_i contractor-7 list pods -n "$ns")" = "yes" ] && others="true"
	if check_criterion "The other RoleBindings in $ns are unchanged" "$others" && [ "$revoked" = "true" ]; then
		((score += 2))
	fi

	Q19_SCORE=$score
	echo "  Question 19 score: $score / 7"
}

score_q20() {
	print_header "Question 20 | Quarantine a Compromised Pod (7 points)"
	local score=0
	local ns="ibis"

	local named="false"
	[ "$(read_word "$LOCAL_EXAM_DIR/20/deployment.txt")" = "web-b" ] && named="true"
	check_criterion "Deployment name saved to exam/course/20/deployment.txt" "$named" && ((score += 1))

	local pol_ok="false"
	"${KCTL[@]}" -n "$ns" get networkpolicy quarantine -o json 2>/dev/null |
		jq -e '.spec.podSelector.matchLabels.quarantine == "true"
			and ((.spec.policyTypes // []) | index("Ingress") and index("Egress"))
			and ((.spec.ingress // []) | length == 0) and ((.spec.egress // []) | length == 0)' >/dev/null 2>&1 && pol_ok="true"
	check_criterion "NetworkPolicy quarantine denies all ingress and egress for quarantine=true" "$pol_ok" && ((score += 2))

	local labels_ok="true" d
	[ "$("${KCTL[@]}" -n "$ns" get deploy web-b -o jsonpath='{.spec.template.metadata.labels.quarantine}' 2>/dev/null)" = "true" ] ||
		labels_ok="false"
	for d in web-a web-c; do
		[ -z "$("${KCTL[@]}" -n "$ns" get deploy "$d" -o jsonpath='{.spec.template.metadata.labels.quarantine}' 2>/dev/null)" ] ||
			labels_ok="false"
	done
	for d in web-a web-b web-c; do
		[ "$("${KCTL[@]}" -n "$ns" get deploy "$d" -o jsonpath='{.status.availableReplicas}' 2>/dev/null)" = "1" ] || labels_ok="false"
	done
	check_criterion "Only the Pods of web-b carry quarantine=true, all three Deployments run" "$labels_ok" && ((score += 2))

	# Test the live traffic: web-b is cut off, web-a still answers.
	local bad_ip good_ip probe
	bad_ip=$("${KCTL[@]}" -n "$ns" get pods -l app=web-b,quarantine=true --field-selector=status.phase=Running -o jsonpath='{.items[0].status.podIP}' 2>/dev/null)
	good_ip=$("${KCTL[@]}" -n "$ns" get pods -l app=web-a --field-selector=status.phase=Running -o jsonpath='{.items[0].status.podIP}' 2>/dev/null)
	local blocked="false" reachable="false"
	if [ -n "$bad_ip" ] && [ -n "$good_ip" ]; then
		probe=$(run_probe "$ns" q20-probe "app=q20-probe" \
			"wget -q -T 4 -O- http://$good_ip:8080/ && echo GOOD_REACHED; wget -q -T 4 -O- http://$bad_ip:8080/ >/dev/null 2>&1 && echo BAD_REACHED || echo BAD_BLOCKED")
		grep -q BAD_BLOCKED <<<"$probe" && blocked="true"
		grep -q GOOD_REACHED <<<"$probe" && reachable="true"
	fi
	check_criterion "The quarantined Pod is not reachable" "$blocked" && ((score += 1))
	if check_criterion "web-a is still reachable" "$reachable" && [ "$blocked" = "true" ]; then
		((score += 1))
	fi

	Q20_SCORE=$score
	echo "  Question 20 score: $score / 7"
}

# === END SCORING FUNCTIONS ===
