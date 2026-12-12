#!/bin/bash
# Writes audit.log for exam 3 Question 19. Setup does not call this script.
# The output is the same on every run: run it by hand and commit audit.log.
set -euo pipefail

OUT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/audit.log"

ATTACKER_IP="203.0.113.77"
REPORTER="system:serviceaccount:payments:reporter"
REPORTER_UID="3f6b2c1e-8d4a-4b7e-9a51-c0d2e7f41a96"
SA_GROUPS='["system:serviceaccounts","system:serviceaccounts:payments","system:authenticated"]'
KUBECTL_UA="kubectl/v1.37.0 (linux/amd64) kubernetes/a1c5e2f"

seed=20261205
r=0
# Sets r to a pseudo-random number in [0, $1).
rnd() {
	seed=$(((seed * 1103515245 + 12345) % 2147483648))
	r=$(((seed / 65536) % $1))
}

id=""
# Sets id to a pseudo-random UUID.
uuid() {
	local h=""
	for _ in 1 2 3 4 5 6 7 8; do
		rnd 65536
		h+=$(printf '%04x' "$r")
	done
	id="${h:0:8}-${h:8:4}-${h:12:4}-${h:16:4}-${h:20:12}"
}

# Time in milliseconds since 2026-12-05T13:00:00Z.
t=0
ts() {
	local ms=$1 s
	s=$((ms / 1000))
	printf '2026-12-05T%02d:%02d:%02d.%03d%03dZ' $((13 + s / 3600)) $((s / 60 % 60)) $((s % 60)) $((ms % 1000)) 417
}

# event VERB URI USER_JSON IP UA OBJREF_JSON CODE [FORBID_MESSAGE]
event() {
	local verb="$1" uri="$2" user="$3" ip="$4" ua="$5" obj="$6" code="$7" msg="${8:-}"
	local status decision="allow" end
	rnd 4000
	t=$((t + 2000 + r))
	rnd 40
	end=$((t + 3 + r))
	uuid
	if [ "$code" = "403" ]; then
		status="{\"metadata\":{},\"status\":\"Failure\",\"message\":\"$msg\",\"reason\":\"Forbidden\",\"details\":{},\"code\":403}"
		decision="forbid"
	else
		status="{\"metadata\":{},\"code\":$code}"
	fi
	printf '{"kind":"Event","apiVersion":"audit.k8s.io/v1","level":"Metadata","auditID":"%s","stage":"ResponseComplete","requestURI":"%s","verb":"%s","user":%s,"sourceIPs":["%s"],"userAgent":"%s","objectRef":%s,"responseStatus":%s,"requestReceivedTimestamp":"%s","stageTimestamp":"%s","annotations":{"authorization.k8s.io/decision":"%s","authorization.k8s.io/reason":""}}\n' \
		"$id" "$uri" "$verb" "$user" "$ip" "$ua" "$obj" "$status" "$(ts "$t")" "$(ts "$end")" "$decision"
}

u_simple() {
	printf '{"username":"%s","groups":["%s","system:authenticated"]}' "$1" "$2"
}

u_reporter() {
	printf '{"username":"%s","uid":"%s","groups":%s,"extra":{"authentication.kubernetes.io/credential-id":["JTI=%s"]%s}}' \
		"$REPORTER" "$REPORTER_UID" "$SA_GROUPS" "$1" "$2"
}

obj() {
	local res="$1" ns="$2" name="${3:-}" group="${4:-}" ver="${5:-v1}" s
	s="{\"resource\":\"$res\""
	[ -n "$ns" ] && s+=",\"namespace\":\"$ns\""
	[ -n "$name" ] && s+=",\"name\":\"$name\""
	[ -n "$group" ] && s+=",\"apiGroup\":\"$group\""
	s+=",\"apiVersion\":\"$ver\"}"
	printf '%s' "$s"
}

background() {
	local u
	rnd 12
	case "$r" in
	0 | 1)
		u='{"username":"system:kube-controller-manager","groups":["system:authenticated"]}'
		event update /apis/coordination.k8s.io/v1/namespaces/kube-system/leases/kube-controller-manager "$u" 192.168.49.2 \
			"kube-controller-manager/v1.37.0 (linux/arm64) kubernetes/a1c5e2f/leader-election" \
			"$(obj leases kube-system kube-controller-manager coordination.k8s.io)" 200
		;;
	2 | 3)
		u='{"username":"system:kube-scheduler","groups":["system:authenticated"]}'
		event update /apis/coordination.k8s.io/v1/namespaces/kube-system/leases/kube-scheduler "$u" 192.168.49.2 \
			"kube-scheduler/v1.37.0 (linux/arm64) kubernetes/a1c5e2f/leader-election" \
			"$(obj leases kube-system kube-scheduler coordination.k8s.io)" 200
		;;
	4)
		u='{"username":"system:node:cks-dojo","groups":["system:nodes","system:authenticated"]}'
		event update /apis/coordination.k8s.io/v1/namespaces/kube-node-lease/leases/cks-dojo "$u" 192.168.49.2 \
			"kubelet/v1.37.0 (linux/arm64) kubernetes/a1c5e2f" \
			"$(obj leases kube-node-lease cks-dojo coordination.k8s.io)" 200
		;;
	5)
		u='{"username":"system:node:cks-dojo-m02","groups":["system:nodes","system:authenticated"]}'
		event update /apis/coordination.k8s.io/v1/namespaces/kube-node-lease/leases/cks-dojo-m02 "$u" 192.168.49.3 \
			"kubelet/v1.37.0 (linux/arm64) kubernetes/a1c5e2f" \
			"$(obj leases kube-node-lease cks-dojo-m02 coordination.k8s.io)" 200
		;;
	6)
		u='{"username":"system:node:cks-dojo-m02","groups":["system:nodes","system:authenticated"]}'
		event get /api/v1/namespaces/payments/secrets/db-password "$u" 192.168.49.3 \
			"kubelet/v1.37.0 (linux/arm64) kubernetes/a1c5e2f" "$(obj secrets payments db-password)" 200
		;;
	7)
		event list /api/v1/namespaces/payments/pods "$(u_simple alice developers)" 192.168.49.1 "$KUBECTL_UA" \
			"$(obj pods payments)" 200
		;;
	8)
		event get /apis/apps/v1/namespaces/payments/deployments/checkout "$(u_simple alice developers)" 192.168.49.1 "$KUBECTL_UA" \
			"$(obj deployments payments checkout apps)" 200
		;;
	9)
		event get /api/v1/namespaces/payments/secrets/db-password "$(u_simple ops-lead operators)" 192.168.49.1 "$KUBECTL_UA" \
			"$(obj secrets payments db-password)" 200
		;;
	10)
		event get /api/v1/namespaces/payments/secrets/reporter-config "$(u_reporter 7d0c55b1-2e4f-4a39-b6f8-91c3d2a0e5f4 \
			',"authentication.kubernetes.io/pod-name":["report-job-29513040-x7k2q"],"authentication.kubernetes.io/node-name":["cks-dojo-m02"]')" \
			10.244.214.9 "reporter/1.4.2" "$(obj secrets payments reporter-config)" 200
		;;
	11)
		event list /apis/discovery.k8s.io/v1/endpointslices "$(u_simple system:serviceaccount:kube-system:coredns system:serviceaccounts)" \
			10.244.49.130 "coredns/v1.12.1 (linux/arm64) kubernetes/a1c5e2f" "$(obj endpointslices "" "" discovery.k8s.io)" 200
		;;
	esac
}

forbid_msg() {
	local verb="$1" res="$2" ns="$3" who="${4:-$REPORTER}"
	if [ -n "$ns" ]; then
		printf '%s is forbidden: User \\"%s\\" cannot %s resource \\"%s\\" in API group \\"\\" in the namespace \\"%s\\"' "$res" "$who" "$verb" "$res" "$ns"
	else
		printf '%s is forbidden: User \\"%s\\" cannot %s resource \\"%s\\" in API group \\"\\" at the cluster scope' "$res" "$who" "$verb" "$res"
	fi
}

attack() {
	local u ns
	u=$(u_reporter c41e9a07-58bd-4f12-a3e6-0b7d9f2c8e51 '')
	event list /api/v1/secrets "$u" "$ATTACKER_IP" "curl/8.5.0" "$(obj secrets "")" 403 "$(forbid_msg list secrets "")"
	background
	for ns in default kube-system kube-public kube-node-lease monitoring ingress-nginx; do
		event list "/api/v1/namespaces/$ns/secrets" "$u" "$ATTACKER_IP" "curl/8.5.0" "$(obj secrets "$ns")" 403 "$(forbid_msg list secrets "$ns")"
	done
	background
	for ns in falco calico-system; do
		event list "/api/v1/namespaces/$ns/secrets" "$u" "$ATTACKER_IP" "curl/8.5.0" "$(obj secrets "$ns")" 403 "$(forbid_msg list secrets "$ns")"
	done
	background
	background
	for name in stripe-api-key db-password webhook-hmac; do
		event get "/api/v1/namespaces/payments/secrets/$name" "$u" "$ATTACKER_IP" "curl/8.5.0" "$(obj secrets payments "$name")" 200
	done
	event get /api/v1/namespaces/kube-system/secrets/admin-token "$u" "$ATTACKER_IP" "curl/8.5.0" \
		"$(obj secrets kube-system admin-token)" 403 "$(forbid_msg get secrets kube-system)"
}

{
	for i in $(seq 1 200); do
		case "$i" in
		61 | 143)
			event list /api/v1/namespaces/kube-system/secrets "$(u_simple dev-intern developers)" 192.168.49.1 "$KUBECTL_UA" \
				"$(obj secrets kube-system)" 403 "$(forbid_msg list secrets kube-system dev-intern)"
			;;
		97)
			event get /api/v1/namespaces/payments/secrets/stripe-api-key "$(u_simple alice developers)" 192.168.49.1 "$KUBECTL_UA" \
				"$(obj secrets payments stripe-api-key)" 403 "$(forbid_msg get secrets payments alice)"
			;;
		120) attack ;;
		*) background ;;
		esac
	done
} >"$OUT"
