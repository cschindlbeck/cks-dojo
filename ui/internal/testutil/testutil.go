// Package testutil holds shared test helpers: a throwaway repo root and a
// fake kubectl. Tests never contact a real cluster.
package testutil

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const examConf = `EXAM_NAME="Fake Exam"
EXAM_ID="cks-simulation1"
EXAM_DURATION=120
TOTAL_QUESTIONS=2
TOTAL_POINTS=5
PASSING_PERCENTAGE=60
MINIKUBE_PROFILE="cks-dojo"
QUESTIONS_FILE="questions.md"
LOCAL_PATH_PREFIX="exam/course"
SCORING_FUNCTIONS="scoring-functions.sh"
`

const scoringFunctions = `#!/bin/bash
# Fake scoring functions. No kubectl, no minikube.
# shellcheck disable=SC2034
EXAM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$EXAM_DIR/../.." && pwd)"
source "$REPO_ROOT/scripts/lib/common.sh"
source "$EXAM_DIR/exam.conf"

score_q1() {
	print_header "Question 1 | First Task (3 points)"
	local score=0
	check_criterion "First criterion" "true" && ((score += 1))
	check_criterion "Second criterion" "true" && ((score += 2))
	Q1_SCORE=$score
	echo "  Question 1 score: $score / 3"
}

score_q2() {
	print_header "Question 2 | Second Task (2 points)"
	local score=0
	check_criterion "Third criterion" "true" && ((score += 1))
	check_criterion "Fourth criterion" "false" && ((score += 1))
	Q2_SCORE=$score
	echo "  Question 2 score: $score / 2"
}
`

const questions = `# Fake Exam

---

## Question 1 | First Task | 3 points

|                | |
| -------------- | ----- |
| **Points**     | 3     |
| **CKS Domain** | Cluster Setup |

### Task

Do the first thing.

---

## Question 2 | Second Task | 2 points

|                | |
| -------------- | ----- |
| **Points**     | 2     |
| **CKS Domain** | System Hardening |

### Task

Do the second thing.
`

// repoRoot finds the real repo root relative to this source file.
func repoRoot(t *testing.T) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("runtime.Caller failed")
	}
	// <repo>/ui/internal/testutil/testutil.go
	return filepath.Join(filepath.Dir(file), "..", "..", "..")
}

func write(t *testing.T, path string, data []byte, mode os.FileMode) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, mode); err != nil {
		t.Fatal(err)
	}
}

// FakeRepo builds a throwaway repo root in t.TempDir() and returns its path.
// common.sh and run-scoring.sh are copies of the real files, read at test
// time. exam.conf, scoring-functions.sh and questions.md are fixtures.
func FakeRepo(t *testing.T) string {
	t.Helper()
	real := repoRoot(t)
	root := t.TempDir()
	exam := filepath.Join(root, "exams", "cks-simulation1")

	common, err := os.ReadFile(filepath.Join(real, "scripts", "lib", "common.sh"))
	if err != nil {
		t.Fatal(err)
	}
	run, err := os.ReadFile(filepath.Join(real, "exams", "cks-simulation1", "run-scoring.sh"))
	if err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(root, "scripts", "lib", "common.sh"), common, 0o644)
	write(t, filepath.Join(exam, "run-scoring.sh"), run, 0o755)
	write(t, filepath.Join(exam, "exam.conf"), []byte(examConf), 0o644)
	write(t, filepath.Join(exam, "scoring-functions.sh"), []byte(scoringFunctions), 0o644)
	write(t, filepath.Join(exam, "questions.md"), []byte(questions), 0o644)
	return root
}

// FakeKubectl writes an executable kubectl script into a new temp dir and puts
// that dir first on PATH. Each call appends its arguments as one line to the
// returned log file, then runs script (bash body, "$@" are the arguments).
func FakeKubectl(t *testing.T, script string) (argsLog string) {
	t.Helper()
	dir := t.TempDir()
	argsLog = filepath.Join(dir, "kubectl-args.log")
	body := "#!/bin/bash\necho \"$*\" >>" + shellQuote(argsLog) + "\n" + script + "\n"
	write(t, filepath.Join(dir, "kubectl"), []byte(body), 0o755)
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return argsLog
}

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}
