package scoring

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	defaultTimeout      = 15 * time.Minute
	defaultProbeTimeout = 10 * time.Second
)

// Runner runs <ExamDir>/run-scoring.sh. Zero timeouts mean 15 min and 10 s.
type Runner struct {
	ExamDir, Profile, LogPath string
	Timeout, ProbeTimeout     time.Duration
}

// Probe asks the API server for /readyz. The context is always explicit.
func (r Runner) Probe(ctx context.Context) error {
	d := r.ProbeTimeout
	if d <= 0 {
		d = defaultProbeTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, d)
	defer cancel()
	out, err := exec.CommandContext(ctx, "kubectl", "--context", r.Profile, "get", "--raw", "/readyz").CombinedOutput()
	if err != nil {
		return fmt.Errorf("kubectl readyz probe: %w: %s", err, out)
	}
	return nil
}

// Score never returns an error. Failures are a Result with OK == false.
func (r Runner) Score(ctx context.Context) Result {
	if err := r.Probe(ctx); err != nil {
		return fail("cluster not reachable", err.Error())
	}
	d := r.Timeout
	if d <= 0 {
		d = defaultTimeout
	}
	tctx, cancel := context.WithTimeout(ctx, d)
	defer cancel()

	// Output goes straight to the log file. No pipe, so a stray grandchild
	// cannot keep Wait blocked.
	if err := os.MkdirAll(filepath.Dir(r.LogPath), 0o700); err != nil {
		return fail("scoring script failed", err.Error())
	}
	logf, err := os.OpenFile(r.LogPath, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return fail("scoring script failed", err.Error())
	}
	if err := logf.Chmod(0o600); err != nil {
		_ = logf.Close()
		return fail("scoring script failed", err.Error())
	}

	cmd := exec.CommandContext(tctx, "bash", filepath.Join(r.ExamDir, "run-scoring.sh"))
	cmd.Stdout = logf
	cmd.Stderr = logf
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	runErr := cmd.Run()
	_ = logf.Close()

	data, _ := os.ReadFile(r.LogPath)
	switch {
	case errors.Is(tctx.Err(), context.DeadlineExceeded) && ctx.Err() == nil:
		return fail("scoring timed out", string(data))
	case runErr != nil:
		return fail("scoring script failed", string(data))
	}
	res, err := Parse(data)
	if err != nil {
		return fail("scoring output has no TOTAL line", string(data))
	}
	return res
}

func fail(reason, log string) Result {
	return Result{Failure: reason, Log: failureLog(log), Questions: []QuestionResult{}}
}

// maxFailureLog is the size limit of the log in a failure result. The file
// scoring.log on disk stays complete.
const maxFailureLog = 64 << 10

// failureLog strips ANSI sequences and '\r' and keeps only the last
// maxFailureLog bytes. A cut starts at a line start (a single line longer
// than the limit is cut inside the line) and gets a marker in front.
func failureLog(log string) string {
	text := ansiRe.ReplaceAllString(log, "")
	text = strings.ReplaceAll(text, "\r", "")
	if len(text) <= maxFailureLog {
		return text
	}
	cut := len(text) - maxFailureLog
	if text[cut-1] != '\n' {
		if i := strings.IndexByte(text[cut:], '\n'); i >= 0 {
			cut += i + 1
		}
	}
	return "[... earlier output cut ...]\n" + text[cut:]
}
