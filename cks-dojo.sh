#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$REPO_ROOT/scripts/lib/seeded.sh"
source "$REPO_ROOT/scripts/lib/nodes.sh"

usage() {
	echo "Usage: $0 [<exam-number> <setup [--reset]|score|recreate [--yes]|exam [--strict] [--new] [--port <port>] [--no-open] [--duration <minutes>]>]"
	echo
	echo "Run without arguments to open the interactive menu."
	echo
	echo "Available exams:"
	local found=0
	for dir in "$REPO_ROOT"/exams/cks-simulation*/; do
		[ -d "$dir" ] || continue
		found=1
		name="$(basename "$dir")"
		num="${name#cks-simulation}"
		echo "  $num  ($name)"
	done
	[ "$found" -eq 0 ] && echo "  (none found under exams/)"
	return 0
}

BOLD='\033[1m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

print_logo() {
	clear
	echo -e "${CYAN}"
	cat <<'LOGO'
   ██████╗██╗  ██╗███████╗    ██████╗  ██████╗      ██╗ ██████╗
  ██╔════╝██║ ██╔╝██╔════╝    ██╔══██╗██╔═══██╗     ██║██╔═══██╗
  ██║     █████╔╝ ███████╗    ██║  ██║██║   ██║     ██║██║   ██║
  ██║     ██╔═██╗ ╚════██║    ██║  ██║██║   ██║██   ██║██║   ██║
  ╚██████╗██║  ██╗███████║    ██████╔╝╚██████╔╝╚█████╔╝╚██████╔╝
   ╚═════╝╚═╝  ╚═╝╚══════╝    ╚═════╝  ╚═════╝  ╚════╝  ╚═════╝
LOGO
	echo -e "${NC}       Local CKS exam simulator on minikube\n"
}

bye() {
	echo -e "\nBye."
	exit 0
}

# Ctrl-C ends the TUI at the menu. During an action it stops only the child
# process. Bash can run the INT trap late (after the child has returned), so
# IN_ACTION stays true until the tui loop is back at the main menu.
IN_ACTION=false
on_interrupt() {
	if [ "$IN_ACTION" = true ]; then
		return 0
	fi
	bye
}

# Reads one key into the named variable, without waiting for Enter.
# Ctrl-D (EOF) ends the TUI.
read_key() {
	local _key _rc
	while true; do
		_rc=0
		IFS= read -rsn1 _key || _rc=$?
		[ "$_rc" -eq 0 ] && break
		# Above 128, a trapped signal interrupted read: read again.
		# Otherwise it is EOF.
		[ "$_rc" -gt 128 ] || bye
	done
	# Drop escape sequences (arrow keys etc.) completely. Callers treat an
	# empty key (also Enter) as "no choice" and redraw without an error.
	if [ "$_key" = $'\e' ]; then
		read -rsn2 -t 1 _ || true
		_key=""
	fi
	printf -v "$1" '%s' "$_key"
}

# Prints a [y/N] prompt and returns 0 only for y/Y.
confirm() {
	local answer
	printf '%s [y/N] ' "$1"
	read_key answer
	echo "$answer"
	case "$answer" in
	[Yy]) return 0 ;;
	*) return 1 ;;
	esac
}

pause() {
	echo
	printf 'Press any key to return to the menu...'
	read_key _
}

invalid_choice() {
	echo -e "\n${RED}Invalid choice: '$1'${NC}"
	sleep 1
}

# Sets SELECTED_NUM and SELECTED_NAME to the chosen exam. With only one exam,
# selects it without a prompt. Returns 1 if the user goes back.
select_exam() {
	local title="$1"
	local nums=() names=() dir name choice i

	for dir in "$REPO_ROOT"/exams/cks-simulation*/; do
		[ -d "$dir" ] || continue
		name="$(basename "$dir")"
		nums+=("${name#cks-simulation}")
		names+=("$(source "$dir/exam.conf" && echo "$EXAM_NAME")")
	done

	if [ "${#nums[@]}" -eq 1 ]; then
		SELECTED_NUM="${nums[0]}"
		SELECTED_NAME="${names[0]}"
		return 0
	fi

	while true; do
		print_logo
		echo -e "${BOLD}${title}${NC}\n"
		if [ "${#nums[@]}" -eq 0 ]; then
			echo "  (no exams found under exams/)"
			pause
			return 1
		fi
		for i in "${!nums[@]}"; do
			echo "  $((i + 1)). ${names[$i]}"
		done
		echo "  b. Back"
		echo
		printf 'Select an exam: '
		# One key is enough for up to 9 exams; with more, read a full line.
		if [ "${#nums[@]}" -le 9 ]; then
			read_key choice
		else
			IFS= read -r choice || bye
		fi
		case "$choice" in
		[Bb]) return 1 ;;
		"") continue ;;
		*[!0-9]*) ;;
		*)
			if [ "$choice" -ge 1 ] && [ "$choice" -le "${#nums[@]}" ]; then
				SELECTED_NUM="${nums[$((choice - 1))]}"
				SELECTED_NAME="${names[$((choice - 1))]}"
				return 0
			fi
			;;
		esac
		invalid_choice "$choice"
	done
}

# Clears the screen and prints the action and exam as a heading.
action_heading() {
	print_logo
	echo -e "${BOLD}$1: ${SELECTED_NAME}${NC}\n"
}

# Runs a command in a child process, so a failing or interrupted action
# returns to the menu instead of ending the TUI.
# Always returns 0 (the script runs with set -e). The exit code of the action
# is in ACTION_RC.
ACTION_RC=0
run_command() {
	local rc=0
	IN_ACTION=true
	"$@" || rc=$?
	ACTION_RC=$rc
	if [ "$rc" -eq 130 ]; then
		echo -e "\n${YELLOW}Action interrupted.${NC}"
	elif [ "$rc" -ne 0 ]; then
		echo -e "\n${RED}Action failed (exit code $rc).${NC}"
	fi
}

# Runs this script with arguments, see run_command.
run_action() {
	run_command "$REPO_ROOT/cks-dojo.sh" "$@"
}

# ensure_cluster <exam-number> <start|score> checks the minikube profile of
# the exam. If it is stopped, offers to start it. If it is missing, offers to
# create it (start only: a new cluster has nothing to score). Returns 1 if the
# caller must go back to the menu.
ensure_cluster() {
	local conf="$REPO_ROOT/exams/cks-simulation${1}/exam.conf" mode="$2" profile args=()
	profile="$(source "$conf" && echo "$MINIKUBE_PROFILE")"
	IFS=' ' read -r -a args < <(source "$conf" && echo "${MINIKUBE_START_ARGS[*]}")
	case "$(cluster_state "$profile")" in
	no-minikube | no-kubectl)
		echo -e "${RED}Error: minikube and kubectl must be installed. See PREREQUISITES.md.${NC}"
		return 1
		;;
	missing)
		echo -e "${YELLOW}The minikube profile '$profile' does not exist.${NC}"
		if [ "$mode" = score ]; then
			echo "There is nothing to score. Start a test exam first."
			return 1
		fi
		echo "Command: minikube start -p $profile ${args[*]}"
		echo
		if ! confirm "Create it now? It takes several minutes."; then
			echo -e "\nCancelled."
			return 1
		fi
		run_command minikube start -p "$profile" "${args[@]}"
		;;
	stopped)
		echo -e "${YELLOW}The minikube profile '$profile' is not running.${NC}"
		echo
		if ! confirm "Start it now?"; then
			echo -e "\nCancelled."
			return 1
		fi
		run_command minikube start -p "$profile"
		;;
	*) return 0 ;;
	esac
	[ "$ACTION_RC" -eq 0 ] || return 1
	run_command kubectl --context "$profile" wait --for=condition=Ready nodes --all --timeout=300s
	[ "$ACTION_RC" -eq 0 ] || return 1
	# The questions of start_exam follow. Ctrl-C there ends the TUI again.
	IN_ACTION=false
	echo
}

count_answer_files() {
	# exam/course/ does not exist before the first setup.
	if [ ! -d "$REPO_ROOT/exam/course" ]; then
		echo 0
		return 0
	fi
	# Files that setup seeded and the user did not edit are not answers.
	local f rel
	while IFS= read -r f; do
		rel="${f#"$REPO_ROOT/exam/course/"}"
		grep -qxF "$(seeded_sum "$f") $rel" "$SEEDED_LIST" 2>/dev/null || echo "$rel"
	done < <(find "$REPO_ROOT/exam/course" -mindepth 2 -type f 2>/dev/null) | wc -l | tr -d ' '
}

# Builds bin/cks-dojo-ui when it is missing or older than a file under ui/.
# Returns 1 when a build is necessary and Go is missing.
build_ui() {
	local bin="$REPO_ROOT/bin/cks-dojo-ui"
	if [ -f "$bin" ] && [ -z "$(find "$REPO_ROOT/ui" -type f -newer "$bin" -print -quit)" ]; then
		return 0
	fi
	if ! command -v go >/dev/null 2>&1; then
		echo "Error: the exam UI needs Go (see PREREQUISITES.md)." >&2
		return 1
	fi
	echo "Building the exam UI..."
	go build -C "$REPO_ROOT/ui" -o "$bin" .
}

start_exam() {
	local files state rest num mode minutes key strict=""
	select_exam "Start a test exam" || return 0
	action_heading "Start a test exam"
	build_ui || {
		pause
		return 0
	}

	state="" rest=""
	read -r state rest < <("$REPO_ROOT/bin/cks-dojo-ui" status --repo-root "$REPO_ROOT") || true
	case "$state" in
	none) ;;
	locked)
		echo -e "${RED}An exam session is running in another terminal (PID $rest). Stop it there with Ctrl-C first.${NC}"
		pause
		return 0
		;;
	active | ended | unreadable)
		case "$state" in
		active)
			read -r num mode minutes <<<"$rest"
			echo "Found a $mode session of exam $num with $minutes minute(s) left."
			;;
		ended)
			num="$rest"
			echo "Found a finished session of exam $num."
			;;
		*)
			# The path is the rest of the line and can hold spaces.
			echo "The session file cannot be read: $rest"
			;;
		esac
		echo
		while true; do
			case "$state" in
			active) printf '  r. Resume   n. New exam (discards the session)   b. Back: ' ;;
			ended) printf '  v. View result   n. New exam   b. Back: ' ;;
			*) printf '  n. New exam (discards the session file)   b. Back: ' ;;
			esac
			read_key key
			echo
			case "$key" in
			[Bb]) return 0 ;;
			[Nn]) break ;;
			[Rr])
				[ "$state" = active ] || {
					invalid_choice "$key"
					continue
				}
				ensure_cluster "$num" start || {
					pause
					return 0
				}
				run_action "$num" exam
				pause
				return 0
				;;
			[Vv])
				[ "$state" = ended ] || {
					invalid_choice "$key"
					continue
				}
				run_action "$num" exam
				pause
				return 0
				;;
			*) invalid_choice "$key" ;;
			esac
		done
		echo
		;;
	*)
		echo -e "\n${RED}Error: could not read the session status.${NC}"
		pause
		return 0
		;;
	esac

	ensure_cluster "$SELECTED_NUM" start || {
		pause
		return 0
	}
	# The questions below come before the next action. IN_ACTION is false here
	# (a resume prompt runs no action, and ensure_cluster resets it), so Ctrl-C
	# at a question ends the TUI as at the main menu.
	if confirm "Strict mode (no pause, result hidden until you ask)?"; then
		strict="--strict"
	fi
	files="$(count_answer_files)"
	if [ "$files" -gt 0 ] && confirm "Found $files answer file(s) from a previous attempt in exam/course/. Delete them?"; then
		run_action "$SELECTED_NUM" setup --reset
	else
		run_action "$SELECTED_NUM" setup
	fi
	if [ "$ACTION_RC" -ne 0 ]; then
		pause
		return 0
	fi
	echo -e "\nAnswers go to exam/course/<question-number>/ in the repo root."
	run_action "$SELECTED_NUM" exam --new ${strict:+"$strict"}
	pause
}

score_exam() {
	select_exam "Score an exam" || return 0
	action_heading "Score an exam"
	ensure_cluster "$SELECTED_NUM" score || {
		pause
		return 0
	}
	run_action "$SELECTED_NUM" score
	pause
}

# Deletes the cluster only. The next "Start a test exam" creates it again and
# runs the setup. An active session is discarded, because a resume runs no
# setup and would find an empty cluster.
reset_cluster() {
	local session="$REPO_ROOT/exam/.session/session.json" confs profile
	local state="none" rest="" num mode minutes
	print_logo
	echo -e "${BOLD}Reset the cluster${NC}\n"

	if [ -f "$session" ]; then
		build_ui || {
			pause
			return 0
		}
		state=""
		read -r state rest < <("$REPO_ROOT/bin/cks-dojo-ui" status --repo-root "$REPO_ROOT") || true
	fi
	case "$state" in
	none | ended | unreadable) ;;
	locked)
		echo -e "${RED}An exam session is running in another terminal (PID $rest). Stop it there with Ctrl-C first.${NC}"
		pause
		return 0
		;;
	active)
		read -r num mode minutes <<<"$rest"
		echo -e "${YELLOW}Found a $mode session of exam $num with $minutes minute(s) left. The reset discards it.${NC}\n"
		;;
	*)
		echo -e "${RED}Error: could not read the session status.${NC}"
		pause
		return 0
		;;
	esac

	# All exams share one minikube profile.
	confs=("$REPO_ROOT"/exams/cks-simulation*/exam.conf)
	profile="$(source "${confs[0]}" && echo "$MINIKUBE_PROFILE")" || {
		echo -e "${RED}Error: no exam found under exams/.${NC}"
		pause
		return 0
	}
	echo -e "${YELLOW}This deletes minikube profile '$profile' with all cluster state.${NC}"
	echo -e "The next \"Start a test exam\" creates the cluster again and runs the setup.\n"
	if ! confirm "Reset the cluster?"; then
		echo -e "\nReset cancelled."
		sleep 1
		return 0
	fi
	run_command minikube delete -p "$profile"
	if [ "$ACTION_RC" -eq 0 ]; then
		[ "$state" != active ] || rm -f "$session"
		echo -e "\nThe cluster is deleted."
	fi
	pause
}

tui() {
	local choice
	trap on_interrupt INT
	while true; do
		IN_ACTION=false
		print_logo
		echo "  1. Start a test exam"
		echo "  2. Score an exam"
		echo "  3. Reset the cluster"
		echo "  4. Exit"
		echo
		printf 'Select an option: '
		read_key choice
		case "$choice" in
		1) start_exam ;;
		2) score_exam ;;
		3) reset_cluster ;;
		4 | [Qq]) bye ;;
		"") ;;
		*) invalid_choice "$choice" ;;
		esac
	done
}

if [ "$#" -eq 0 ] && [ -t 0 ]; then
	tui
fi

if [ "$#" -lt 2 ]; then
	usage
	exit 1
fi

NUM="$1"
ACTION="$2"
EXAM_DIR="$REPO_ROOT/exams/cks-simulation${NUM}"

if [ ! -d "$EXAM_DIR" ]; then
	echo "Error: no exam found for number '$NUM' (expected $EXAM_DIR)" >&2
	usage
	exit 1
fi

case "$ACTION" in
setup)
	exec "$EXAM_DIR/setup.sh" "${@:3}"
	;;
score)
	exec "$EXAM_DIR/run-scoring.sh"
	;;
exam)
	build_ui
	exec "$REPO_ROOT/bin/cks-dojo-ui" serve --repo-root "$REPO_ROOT" --exam "$NUM" "${@:3}"
	;;
recreate)
	source "$EXAM_DIR/exam.conf"
	if [ "${3:-}" != "--yes" ]; then
		read -r -p "Delete minikube profile '$MINIKUBE_PROFILE' and create it again? [y/N] " answer
		case "$answer" in
		[Yy]) ;;
		*)
			echo "Aborted."
			exit 1
			;;
		esac
	fi
	minikube delete -p "$MINIKUBE_PROFILE"
	minikube start -p "$MINIKUBE_PROFILE" "${MINIKUBE_START_ARGS[@]}"
	kubectl --context "$MINIKUBE_PROFILE" wait --for=condition=Ready nodes --all --timeout=300s
	exec "$EXAM_DIR/setup.sh" --reset
	;;
*)
	echo "Error: unknown action '$ACTION' (expected 'setup', 'score', 'recreate' or 'exam')" >&2
	usage
	exit 1
	;;
esac
