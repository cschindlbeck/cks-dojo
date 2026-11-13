package scoring

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"cks-dojo/ui/internal/testutil"
)

func newRunner(t *testing.T, root string) Runner {
	t.Helper()
	return Runner{
		ExamDir:      filepath.Join(root, "exams", "cks-simulation1"),
		Profile:      "cks-dojo",
		LogPath:      filepath.Join(t.TempDir(), "scoring.log"),
		Timeout:      time.Minute,
		ProbeTimeout: 10 * time.Second,
	}
}

func TestScoreWithRealHelpers(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, `echo ok`)
	r := newRunner(t, root)

	res := r.Score(context.Background())
	if !res.OK {
		t.Fatalf("want OK, got %+v", res)
	}
	if len(res.Questions) != 2 {
		t.Fatalf("got %d questions", len(res.Questions))
	}
	if q := res.Questions[0]; q.Number != 1 || q.Score != 3 || q.Max != 3 || len(q.Criteria) != 2 {
		t.Errorf("q1: %+v", q)
	}
	if q := res.Questions[1]; q.Number != 2 || q.Score != 1 || q.Max != 2 || len(q.Criteria) != 2 || q.Criteria[1].Passed {
		t.Errorf("q2: %+v", q)
	}
	if res.Total != 4 || res.Max != 5 || res.Threshold != 3 || !res.Passed {
		t.Errorf("verdict: %+v", res)
	}
	st, err := os.Stat(r.LogPath)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Errorf("log mode %v, want 0600", st.Mode().Perm())
	}
}

func TestScoreClusterDown(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, `exit 1`)
	marker := filepath.Join(t.TempDir(), "ran")
	r := newRunner(t, root)
	script := "#!/bin/bash\ntouch " + marker + "\n"
	if err := os.WriteFile(filepath.Join(r.ExamDir, "run-scoring.sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	res := r.Score(context.Background())
	if res.OK || res.Failure != "cluster not reachable" {
		t.Fatalf("got %+v", res)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("scoring script ran although the probe failed")
	}
}

func TestScoreTimeout(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, `echo ok`)
	pidFile := filepath.Join(t.TempDir(), "pid")
	r := newRunner(t, root)
	r.Timeout = 200 * time.Millisecond
	script := "#!/bin/bash\nsleep 30 &\necho $! >" + pidFile + "\nwait\n"
	if err := os.WriteFile(filepath.Join(r.ExamDir, "run-scoring.sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	res := r.Score(context.Background())
	if res.OK || res.Failure != "scoring timed out" {
		t.Fatalf("got %+v", res)
	}
	data, err := os.ReadFile(pidFile)
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(2 * time.Second)
	for syscall.Kill(pid, 0) == nil {
		if time.Now().After(deadline) {
			_ = syscall.Kill(pid, syscall.SIGKILL)
			t.Fatal("child process still alive after timeout")
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestScoreScriptFailed(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, `echo ok`)
	r := newRunner(t, root)
	script := "#!/bin/bash\necho boom\nexit 3\n"
	if err := os.WriteFile(filepath.Join(r.ExamDir, "run-scoring.sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	res := r.Score(context.Background())
	if res.OK || res.Failure != "scoring script failed" || !strings.Contains(res.Log, "boom") {
		t.Fatalf("got %+v", res)
	}
}

func TestScoreNoTotal(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, `echo ok`)
	r := newRunner(t, root)
	script := "#!/bin/bash\necho nothing useful\n"
	if err := os.WriteFile(filepath.Join(r.ExamDir, "run-scoring.sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	res := r.Score(context.Background())
	if res.OK || res.Failure != "scoring output has no TOTAL line" || !strings.Contains(res.Log, "nothing useful") {
		t.Fatalf("got %+v", res)
	}
}

func TestProbeUsesContext(t *testing.T) {
	root := testutil.FakeRepo(t)
	argsLog := testutil.FakeKubectl(t, `echo ok`)
	r := newRunner(t, root)
	if err := r.Probe(context.Background()); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(argsLog)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.TrimSpace(string(data)); !strings.HasPrefix(got, "--context cks-dojo ") || !strings.HasSuffix(got, "get --raw /readyz") {
		t.Errorf("kubectl args: %q", got)
	}
}
