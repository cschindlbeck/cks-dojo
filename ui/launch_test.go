package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"cks-dojo/ui/internal/session"
	"cks-dojo/ui/internal/testutil"

	"github.com/coder/websocket"
)

const waitLimit = 20 * time.Second

// binPath is the cks-dojo-ui binary that TestMain builds for the end-to-end
// tests.
var binPath string

func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "cks-dojo-ui-bin-")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	binPath = filepath.Join(dir, "cks-dojo-ui")
	out, err := exec.Command("go", "build", "-o", binPath, ".").CombinedOutput()
	if err != nil {
		fmt.Fprintf(os.Stderr, "build cks-dojo-ui: %v\n%s", err, out)
		_ = os.RemoveAll(dir)
		os.Exit(1)
	}
	code := m.Run()
	_ = os.RemoveAll(dir)
	os.Exit(code)
}

// brokenSessionDir returns a session dir whose session.json is not JSON.
func brokenSessionDir(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "exam", ".session")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "session.json"), []byte("{broken"), 0o600); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestDecide(t *testing.T) {
	broken := brokenSessionDir(t)
	_, unreadable := session.Peek(broken)
	if !errors.Is(unreadable, session.ErrUnreadable) {
		t.Fatalf("Peek of a broken file: %v", unreadable)
	}
	brokenPath := filepath.Join(broken, "session.json")

	running := session.State{ExamNumber: "1", Mode: session.ModePractice, Status: session.StatusRunning}
	paused := session.State{ExamNumber: "1", Mode: session.ModePractice, Status: session.StatusPaused}
	ended := session.State{ExamNumber: "1", Mode: session.ModeStrict, Status: session.StatusEnded}
	other := session.State{ExamNumber: "2", Mode: session.ModePractice, Status: session.StatusPaused}
	otherEnded := session.State{ExamNumber: "2", Mode: session.ModePractice, Status: session.StatusEnded}

	cases := []struct {
		name     string
		peek     session.State
		peekErr  error
		forceNew bool
		want     action
		errHas   []string // non-empty: an error is expected
	}{
		{name: "no session", peekErr: session.ErrNoSession, want: actNew},
		{name: "no session, --new", peekErr: session.ErrNoSession, forceNew: true, want: actNew},
		{name: "running, same exam", peek: running, want: actResume},
		{name: "paused, same exam", peek: paused, want: actResume},
		{name: "active, --new", peek: running, forceNew: true, want: actNew},
		{name: "ended, same exam", peek: ended, want: actResume},
		{name: "ended, --new", peek: ended, forceNew: true, want: actNew},
		{name: "other exam", peek: other, errHas: []string{"exam 2", "use --new to discard it"}},
		{name: "other exam, ended", peek: otherEnded, errHas: []string{"exam 2", "use --new to discard it"}},
		{name: "other exam, --new", peek: other, forceNew: true, want: actNew},
		{name: "unreadable", peekErr: unreadable, errHas: []string{brokenPath, "use --new to discard it"}},
		{name: "unreadable, --new", peekErr: unreadable, forceNew: true, want: actNew},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := decide(c.peek, c.peekErr, "1", c.forceNew)
			if len(c.errHas) > 0 {
				if err == nil {
					t.Fatalf("decide = %v, want an error", got)
				}
				for _, s := range c.errHas {
					if !strings.Contains(err.Error(), s) {
						t.Errorf("error %q does not contain %q", err, s)
					}
				}
				return
			}
			if err != nil || got != c.want {
				t.Fatalf("decide = %v, %v, want %v", got, err, c.want)
			}
		})
	}
}

func TestStatusLine(t *testing.T) {
	now := time.Date(2026, 11, 13, 12, 0, 0, 0, time.UTC)
	mins := func(n float64) time.Duration { return time.Duration(n * float64(time.Minute)) }
	at := func(d time.Duration) *time.Time { v := now.Add(d); return &v }
	practice := func(elapsed time.Duration) session.State {
		return session.State{
			ExamNumber: "1", Mode: session.ModePractice, Status: session.StatusPaused,
			DurationMS: mins(120).Milliseconds(), ElapsedMS: elapsed.Milliseconds(),
		}
	}
	strict := func(startedAgo time.Duration) session.State {
		return session.State{
			ExamNumber: "1", Mode: session.ModeStrict, Status: session.StatusRunning,
			StartedAt: now.Add(-startedAgo), DurationMS: mins(120).Milliseconds(),
		}
	}
	// A crashed practice session counts its running span up to the last
	// heartbeat, like session.Open does on resume.
	crashed := practice(mins(10))
	crashed.Status = session.StatusRunning
	crashed.RunningSince = at(-mins(60))
	crashed.LastHeartbeat = now.Add(-mins(40))
	endedState := practice(mins(30))
	endedState.Status = session.StatusEnded
	scoringState := practice(mins(30))
	scoringState.Status = session.StatusScoring

	broken := brokenSessionDir(t)
	_, unreadable := session.Peek(broken)
	dirAsFile := filepath.Join(t.TempDir(), "exam", ".session")
	if err := os.MkdirAll(filepath.Join(dirAsFile, "session.json"), 0o700); err != nil {
		t.Fatal(err)
	}
	_, unreadableDir := session.Peek(dirAsFile)

	cases := []struct {
		name    string
		peek    session.State
		peekErr error
		want    string
	}{
		{"no session", session.State{}, session.ErrNoSession, "none"},
		{"practice, rounded up", practice(mins(33) + 30*time.Second), nil, "active 1 practice 87"},
		{"practice, whole minutes", practice(mins(33)), nil, "active 1 practice 87"},
		{"practice, no time left", practice(mins(120)), nil, "active 1 practice 0"},
		{"practice crashed while running", crashed, nil, "active 1 practice 90"},
		{"strict, time left", strict(mins(30) + time.Second), nil, "active 1 strict 90"},
		{"strict, deadline passed", strict(mins(130)), nil, "active 1 strict 0"},
		{"ended", endedState, nil, "ended 1"},
		{"scoring counts as ended", scoringState, nil, "ended 1"},
		{"unreadable", session.State{}, unreadable, "unreadable " + filepath.Join(broken, "session.json")},
		{"unreadable, path is a directory", session.State{}, unreadableDir, "unreadable " + filepath.Join(dirAsFile, "session.json")},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := statusLine(c.peek, c.peekErr, now); got != c.want {
				t.Fatalf("statusLine = %q, want %q", got, c.want)
			}
		})
	}
}

func TestBrowserCommand(t *testing.T) {
	for goos, want := range map[string]string{"darwin": "open", "linux": "xdg-open"} {
		if got, err := browserCommand(goos); err != nil || got != want {
			t.Errorf("browserCommand(%q) = %q, %v, want %q", goos, got, err, want)
		}
	}
	if _, err := browserCommand("windows"); err == nil {
		t.Error("browserCommand(windows): want an error")
	}
}

// The opener runs in its own session, so a Ctrl-C in the server terminal
// does not reach a browser that the opener started.
func TestOpenerCommandOwnSession(t *testing.T) {
	const target = "http://127.0.0.1:1/?token=x"
	cmd, err := openerCommand(target)
	if err != nil {
		t.Fatal(err)
	}
	name, _ := browserCommand(runtime.GOOS)
	if len(cmd.Args) != 2 || cmd.Args[0] != name || cmd.Args[1] != target {
		t.Errorf("args = %q, want [%s %s]", cmd.Args, name, target)
	}
	if cmd.SysProcAttr == nil || !cmd.SysProcAttr.Setsid {
		t.Errorf("SysProcAttr = %+v, want Setsid", cmd.SysProcAttr)
	}
}

func TestRunUsageErrors(t *testing.T) {
	root := t.TempDir()
	cases := [][]string{
		{},
		{"bogus"},
		{"serve", "--exam", "1"},
		{"serve", "--repo-root", root},
		{"serve", "--repo-root", root, "--exam", "abc"},
		{"serve", "--repo-root", root, "--exam", "../1"},
		{"serve", "--repo-root", root, "--exam", ""},
		{"serve", "--repo-root", root, "--exam", "1", "--duration", "0"},
		{"serve", "--repo-root", root, "--exam", "1", "--duration", "-5"},
		{"serve", "--repo-root", root, "--exam", "1", "--port", "65536"},
		{"serve", "--repo-root", root, "--exam", "1", "--port", "-1"},
		{"serve", "--repo-root", root, "--exam", "1", "extra"},
		{"serve", "--repo-root", root, "--exam", "1", "--unknown"},
		{"status"},
		{"status", "--repo-root", root, "extra"},
	}
	for _, args := range cases {
		var stdout, stderr bytes.Buffer
		if code := run(args, &stdout, &stderr); code != 2 {
			t.Errorf("run(%q) = %d, want 2 (stdout %q, stderr %q)", args, code, stdout.String(), stderr.String())
		}
		if !strings.Contains(stderr.String(), "usage:") {
			t.Errorf("run(%q): stderr %q has no usage text", args, stderr.String())
		}
	}
}

func TestStatusCommand(t *testing.T) {
	root := t.TempDir()
	var stdout, stderr bytes.Buffer
	if code := run([]string{"status", "--repo-root", root}, &stdout, &stderr); code != 0 {
		t.Fatalf("status exit %d, stderr %q", code, stderr.String())
	}
	if stdout.String() != "none\n" {
		t.Fatalf("status printed %q, want %q", stdout.String(), "none\n")
	}
	// status is read-only: it creates no session directory.
	if _, err := os.Stat(sessionDir(root)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("status created the session dir or stat failed: %v", err)
	}
}

// statusOf runs "status" and returns its output.
func statusOf(t *testing.T, root string) string {
	t.Helper()
	var stdout, stderr bytes.Buffer
	if code := run([]string{"status", "--repo-root", root}, &stdout, &stderr); code != 0 {
		t.Fatalf("status exit %d, stderr %q", code, stderr.String())
	}
	return stdout.String()
}

func TestStatusCommandLocked(t *testing.T) {
	root := t.TempDir()
	dir := sessionDir(root)
	release, err := session.Lock(dir)
	if err != nil {
		t.Fatal(err)
	}
	if got, want := statusOf(t, root), fmt.Sprintf("locked %d\n", os.Getpid()); got != want {
		t.Fatalf("status printed %q, want %q", got, want)
	}
	// A lock file without a PID gives "unknown".
	if err := os.Truncate(filepath.Join(dir, "lock"), 0); err != nil {
		t.Fatal(err)
	}
	if got := statusOf(t, root); got != "locked unknown\n" {
		t.Fatalf("status printed %q, want %q", got, "locked unknown\n")
	}
	// status released its try at once: the holder still has the lock.
	if _, err := session.Lock(dir); !errors.Is(err, session.ErrLocked) {
		t.Fatalf("Lock after status: %v, want ErrLocked", err)
	}

	release()
	if got := statusOf(t, root); got != "none\n" {
		t.Fatalf("after release: status printed %q, want %q", got, "none\n")
	}
	// The free lock does not stay taken by status.
	again, err := session.Lock(dir)
	if err != nil {
		t.Fatalf("Lock after status on a free lock: %v", err)
	}
	again()
}

// End-to-end tests. They run the built binary with a fake repo root and a
// fake kubectl first on PATH. No test reaches a real cluster.

const fakeKubeconfig = `apiVersion: v1
kind: Config
current-context: cks-dojo
`

// kubectlScript answers the probe with probeExit and prints a fake kubeconfig.
func kubectlScript(probeExit int) string {
	return fmt.Sprintf(`case "$*" in
*"get --raw /readyz"*) exit %d ;;
*"config view"*) printf '%%s' %q ;;
esac
exit 0`, probeExit, fakeKubeconfig)
}

// syncBuffer collects the output of a process.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

type proc struct {
	cmd    *exec.Cmd
	stdout *syncBuffer
	output *syncBuffer // stdout and stderr
	done   chan struct{}
	err    error // valid after done
}

// startBin starts the binary in a clean environment: fake kubectl first on
// PATH (set by testutil.FakeKubectl), HOME and KUBECONFIG in temp dirs.
// The process is killed at test end if it still runs.
func startBin(t *testing.T, args ...string) *proc {
	t.Helper()
	home := t.TempDir()
	p := &proc{stdout: &syncBuffer{}, output: &syncBuffer{}, done: make(chan struct{})}
	p.cmd = exec.Command(binPath, args...)
	p.cmd.Env = append(os.Environ(), "HOME="+home, "KUBECONFIG="+filepath.Join(home, "no-kubeconfig"))
	p.cmd.Stdout = io.MultiWriter(p.stdout, p.output)
	p.cmd.Stderr = p.output
	if err := p.cmd.Start(); err != nil {
		t.Fatal(err)
	}
	go func() {
		p.err = p.cmd.Wait()
		close(p.done)
	}()
	t.Cleanup(func() {
		select {
		case <-p.done:
		default:
			_ = p.cmd.Process.Kill()
			<-p.done
		}
	})
	return p
}

// wait returns the exit code.
func (p *proc) wait(t *testing.T) int {
	t.Helper()
	select {
	case <-p.done:
	case <-time.After(waitLimit):
		t.Fatalf("process did not exit, output:\n%s", p.output.String())
	}
	var exit *exec.ExitError
	switch {
	case p.err == nil:
		return 0
	case errors.As(p.err, &exit):
		return exit.ExitCode()
	}
	t.Fatalf("wait: %v", p.err)
	return -1
}

var urlLine = regexp.MustCompile(`(?m)^  URL:       (http://127\.0\.0\.1:\d+/\?token=(\S+))$`)

// url waits for the URL line and returns the URL and the token.
func (p *proc) url(t *testing.T) (string, string) {
	t.Helper()
	deadline := time.Now().Add(waitLimit)
	for {
		if m := urlLine.FindStringSubmatch(p.stdout.String()); m != nil {
			return m[1], m[2]
		}
		select {
		case <-p.done:
			t.Fatalf("process exited before the URL line, output:\n%s", p.output.String())
		default:
		}
		if time.Now().After(deadline) {
			t.Fatalf("no URL line, output:\n%s", p.output.String())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// stop sends SIGINT and expects exit code 0.
func (p *proc) stop(t *testing.T) {
	t.Helper()
	p.stopWith(t, syscall.SIGINT)
}

// stopWith sends sig and expects exit code 0.
func (p *proc) stopWith(t *testing.T, sig syscall.Signal) {
	t.Helper()
	if err := p.cmd.Process.Signal(sig); err != nil {
		t.Fatal(err)
	}
	if code := p.wait(t); code != 0 {
		t.Fatalf("exit code %d after %v, output:\n%s", code, sig, p.output.String())
	}
}

// browser is an HTTP client with a cookie jar that did the token exchange.
type browser struct {
	client *http.Client
	base   string
}

func openURL(t *testing.T, rawURL string) *browser {
	t.Helper()
	u, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	jar, err := cookiejar.New(nil)
	if err != nil {
		t.Fatal(err)
	}
	b := &browser{client: &http.Client{Jar: jar, Timeout: waitLimit}, base: "http://" + u.Host}
	resp, err := b.client.Get(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !strings.HasPrefix(resp.Header.Get("Content-Type"), "text/html") {
		t.Fatalf("GET URL: code %d, type %q, body %q", resp.StatusCode, resp.Header.Get("Content-Type"), body)
	}
	return b
}

func (b *browser) do(t *testing.T, method, path, body string) []byte {
	t.Helper()
	req, err := http.NewRequest(method, b.base+path, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Origin", b.base)
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := b.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 200 {
		t.Fatalf("%s %s: code %d, body %s", method, path, resp.StatusCode, raw)
	}
	return raw
}

func (b *browser) state(t *testing.T) session.Snapshot {
	t.Helper()
	var s session.Snapshot
	if err := json.Unmarshal(b.do(t, "GET", "/api/state", ""), &s); err != nil {
		t.Fatal(err)
	}
	return s
}

func readState(t *testing.T, root string) session.State {
	t.Helper()
	st, err := session.Peek(filepath.Join(root, "exam", ".session"))
	if err != nil {
		t.Fatal(err)
	}
	return st
}

func TestServeEndToEnd(t *testing.T) {
	root := testutil.FakeRepo(t)
	argsLog := testutil.FakeKubectl(t, kubectlScript(0))
	args := []string{"serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0"}

	p := startBin(t, args...)
	rawURL, token := p.url(t)
	b := openURL(t, rawURL)
	if s := b.state(t); s.Status != session.StatusRunning || s.Mode != session.ModePractice {
		t.Fatalf("state %+v, want running practice", s)
	}
	b.do(t, "POST", "/api/current", `{"number":2}`)
	p.stop(t)

	out := p.output.String()
	for _, want := range []string{
		"CKS Dojo exam session\n  Exam:      Fake Exam\n  Mode:      practice\n  Remaining: 120 minutes\n",
		"Press Ctrl-C to stop the session.\n",
		"Session stopped. The clock is paused. Run \"./cks-dojo.sh 1 exam\" to resume.\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
	if n := strings.Count(out, token); n != 1 {
		t.Errorf("token appears %d times in the output, want 1 (URL line only):\n%s", n, out)
	}
	if st := readState(t, root); st.Status != session.StatusPaused {
		t.Fatalf("session.json status %q, want paused", st.Status)
	}

	status := startBin(t, "status", "--repo-root", root)
	if code := status.wait(t); code != 0 || status.output.String() != "active 1 practice 120\n" {
		t.Fatalf("status: exit %d, output %q", code, status.output.String())
	}

	p2 := startBin(t, args...)
	rawURL2, _ := p2.url(t)
	b2 := openURL(t, rawURL2)
	s := b2.state(t)
	if s.Status != session.StatusPaused || s.Current != 2 || !slices.Equal(s.Visited, []int{1, 2}) {
		t.Fatalf("after restart: state %+v, want paused, current 2, visited [1 2]", s)
	}
	p2.stop(t)
	if out := p2.output.String(); !strings.Contains(out, "  Mode:      practice\n  Remaining: 120 minutes (paused)\n") {
		t.Errorf("resumed banner lacks the paused remaining time:\n%s", out)
	}

	raw, err := os.ReadFile(argsLog)
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		if line == "completion bash" { // the exam shell rc file, no cluster call
			continue
		}
		if !strings.Contains(line, "--context cks-dojo") {
			t.Errorf("kubectl call without --context cks-dojo: %q", line)
		}
	}
}

// A closed terminal window sends SIGHUP. The server stops cleanly and saves
// the session, as after Ctrl-C.
func TestServeStopsOnSIGHUP(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))

	p := startBin(t, "serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0")
	rawURL, _ := p.url(t)
	if s := openURL(t, rawURL).state(t); s.Status != session.StatusRunning {
		t.Fatalf("state %+v, want running", s)
	}
	p.stopWith(t, syscall.SIGHUP)
	if out := p.output.String(); !strings.Contains(out, "Session stopped. The clock is paused.") {
		t.Errorf("no final line, output:\n%s", out)
	}
	if st := readState(t, root); st.Status != session.StatusPaused || st.RunningSince != nil {
		t.Fatalf("session.json status %q, running since %v, want paused and saved", st.Status, st.RunningSince)
	}
}

func TestServeRefusesWhenClusterDown(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(1))

	p := startBin(t, "serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0")
	if code := p.wait(t); code != 1 {
		t.Fatalf("exit code %d, want 1, output:\n%s", code, p.output.String())
	}
	if out := p.output.String(); !strings.Contains(out, "Cluster 'cks-dojo' does not answer.") {
		t.Fatalf("output lacks the cluster message:\n%s", out)
	}
	if _, err := os.Stat(filepath.Join(root, "exam", ".session", "session.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("session.json exists or stat failed: %v", err)
	}
}

func TestServeSecondInstance(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))
	args := []string{"serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0"}

	first := startBin(t, args...)
	first.url(t)

	second := startBin(t, args...)
	if code := second.wait(t); code != 1 {
		t.Fatalf("second: exit code %d, want 1, output:\n%s", code, second.output.String())
	}
	want := fmt.Sprintf("Another cks-dojo-ui process (PID %d) uses this session.", first.cmd.Process.Pid)
	if out := second.output.String(); !strings.Contains(out, want) {
		t.Fatalf("second: output lacks %q:\n%s", want, out)
	}

	// status names the server that holds the session.
	status := startBin(t, "status", "--repo-root", root)
	wantStatus := fmt.Sprintf("locked %d\n", first.cmd.Process.Pid)
	if code := status.wait(t); code != 0 || status.output.String() != wantStatus {
		t.Fatalf("status: exit %d, output %q, want %q", code, status.output.String(), wantStatus)
	}
	first.stop(t)
}

func TestServeResumeNoteAndOtherExam(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))
	base := []string{"serve", "--repo-root", root, "--no-open", "--port", "0"}

	p := startBin(t, append(base, "--exam", "1", "--strict", "--duration", "5")...)
	p.url(t)
	p.stop(t)
	if out := p.output.String(); !strings.Contains(out, "Mode:      strict\n  Remaining: 5 minutes\n") ||
		!strings.Contains(out, "Session stopped. The clock keeps running (strict mode).\n") {
		t.Fatalf("strict run output:\n%s", out)
	}

	// Resume: --strict and --duration do not apply. The logs are kept.
	sessDir := filepath.Join(root, "exam", ".session")
	for _, name := range []string{"scoring.log", "bash_history"} {
		if err := os.WriteFile(filepath.Join(sessDir, name), []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	p2 := startBin(t, append(base, "--exam", "1", "--duration", "60")...)
	p2.url(t)
	p2.stop(t)
	if out := p2.output.String(); !strings.Contains(out, "Resuming the existing strict session. --strict and --duration apply only to a new session.\n") {
		t.Fatalf("resume output lacks the note:\n%s", out)
	}
	for _, name := range []string{"scoring.log", "bash_history"} {
		if _, err := os.Stat(filepath.Join(sessDir, name)); err != nil {
			t.Fatalf("resume removed %s: %v", name, err)
		}
	}

	// A session of exam 1 blocks exam 2 without --new. The exam dir of exam 2
	// is a copy of exam 1.
	if err := os.CopyFS(filepath.Join(root, "exams", "cks-simulation2"), os.DirFS(filepath.Join(root, "exams", "cks-simulation1"))); err != nil {
		t.Fatal(err)
	}
	p3 := startBin(t, append(base, "--exam", "2")...)
	if code := p3.wait(t); code != 1 || !strings.Contains(p3.output.String(), "use --new to discard it") {
		t.Fatalf("other exam: exit %d, output:\n%s", code, p3.output.String())
	}

	// --new discards it and removes the old scoring log and shell history.
	for _, name := range []string{"scoring.log", "bash_history"} {
		if err := os.WriteFile(filepath.Join(sessDir, name), []byte("old"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	p4 := startBin(t, append(base, "--exam", "2", "--new")...)
	p4.url(t)
	for _, name := range []string{"scoring.log", "bash_history"} {
		if _, err := os.Stat(filepath.Join(sessDir, name)); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("old %s still there: %v", name, err)
		}
	}
	p4.stop(t)
	if st := readState(t, root); st.ExamNumber != "2" || st.Mode != session.ModePractice {
		t.Fatalf("after --new: exam %q mode %q, want 2 practice", st.ExamNumber, st.Mode)
	}
}

func TestServePortInUse(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))

	first := startBin(t, "serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0")
	rawURL, _ := first.url(t)
	u, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	port := u.Port()
	first.stop(t)

	// Hold the port with a listener of the test.
	ln, err := net.Listen("tcp", "127.0.0.1:"+port)
	if err != nil {
		t.Skipf("port %s taken meanwhile: %v", port, err)
	}
	defer func() { _ = ln.Close() }()

	// The port check comes before the session starts: a failed --new
	// --strict start leaves the old session file as it was.
	statePath := filepath.Join(root, "exam", ".session", "session.json")
	before, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	p := startBin(t, "serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", port, "--new", "--strict")
	if code := p.wait(t); code != 1 || !strings.Contains(p.output.String(), "Cannot listen on 127.0.0.1:"+port) {
		t.Fatalf("port in use: exit %d, output:\n%s", code, p.output.String())
	}
	after, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Fatalf("session.json changed after a failed start:\nbefore %s\nafter %s", before, after)
	}
}

func TestServeStopsWithOpenStreams(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))

	p := startBin(t, "serve", "--repo-root", root, "--exam", "1", "--no-open", "--port", "0")
	rawURL, _ := p.url(t)
	b := openURL(t, rawURL)

	// Event stream, read until it ends.
	evCtx, evCancel := context.WithCancel(context.Background())
	defer evCancel()
	req, err := http.NewRequestWithContext(evCtx, "GET", b.base+"/api/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	streamClient := &http.Client{Jar: b.client.Jar} // no client timeout on a stream
	resp, err := streamClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 200 {
		t.Fatalf("events: code %d", resp.StatusCode)
	}
	streamEnded := make(chan struct{})
	go func() {
		defer close(streamEnded)
		defer func() { _ = resp.Body.Close() }()
		_, _ = io.Copy(io.Discard, resp.Body)
	}()

	// Terminal 1 WebSocket: read the replay, then ask the shell for its PID.
	wsCtx, wsCancel := context.WithTimeout(context.Background(), waitLimit)
	defer wsCancel()
	conn, _, err := websocket.Dial(wsCtx, "ws"+strings.TrimPrefix(b.base, "http")+"/ws/term/1", &websocket.DialOptions{
		HTTPClient: b.client,
		HTTPHeader: http.Header{"Origin": {b.base}},
	})
	if err != nil {
		t.Fatalf("dial terminal 1: %v", err)
	}
	defer func() { _ = conn.CloseNow() }()
	if _, _, err := conn.Read(wsCtx); err != nil {
		t.Fatalf("read replay: %v", err)
	}
	if err := conn.Write(wsCtx, websocket.MessageBinary, []byte("echo \"PID=$$\"\n")); err != nil {
		t.Fatal(err)
	}
	pidRe := regexp.MustCompile(`PID=(\d+)`)
	var termOut []byte
	shellPID := 0
	for shellPID == 0 {
		_, data, err := conn.Read(wsCtx)
		if err != nil {
			t.Fatalf("read terminal output: %v (so far %q)", err, termOut)
		}
		termOut = append(termOut, data...)
		if m := pidRe.FindSubmatch(termOut); m != nil {
			if _, err := fmt.Sscan(string(m[1]), &shellPID); err != nil {
				t.Fatal(err)
			}
		}
	}
	// The socket must keep being read, or a blocked write could hide a hang.
	go func() {
		for {
			if _, _, err := conn.Read(context.Background()); err != nil {
				return
			}
		}
	}()

	start := time.Now()
	if err := p.cmd.Process.Signal(syscall.SIGINT); err != nil {
		t.Fatal(err)
	}
	select {
	case <-p.done:
	case <-time.After(1500 * time.Millisecond):
		// Without the cancel of the base context, the stop takes about 2 s
		// (the HTTP shutdown timeout).
		t.Fatalf("server still runs 1.5 s after SIGINT, output:\n%s", p.output.String())
	}
	t.Logf("server stopped %v after SIGINT", time.Since(start).Round(time.Millisecond))
	if code := p.wait(t); code != 0 {
		t.Fatalf("exit code %d, output:\n%s", code, p.output.String())
	}
	if out := p.output.String(); !strings.Contains(out, "\nSession stopped. ") {
		t.Fatalf("no final line, output:\n%s", out)
	}
	select {
	case <-streamEnded:
	case <-time.After(waitLimit):
		t.Fatal("event stream still open after the server exited")
	}
	deadline := time.Now().Add(waitLimit)
	for syscall.Kill(shellPID, 0) == nil {
		if time.Now().After(deadline) {
			t.Fatalf("shell PID %d still runs after the server exited", shellPID)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func TestServeCancelledStart(t *testing.T) {
	root := testutil.FakeRepo(t)
	testutil.FakeKubectl(t, kubectlScript(0))
	ctx, cancel := context.WithCancel(context.Background())
	cancel() // the signal came before the start finished

	var stdout, stderr bytes.Buffer
	o := serveOptions{repoRoot: root, exam: "1", noOpen: true}
	if code := serveContext(ctx, func() {}, o, &stdout, &stderr); code != 0 {
		t.Fatalf("exit code %d, want 0 (stdout %q, stderr %q)", code, stdout.String(), stderr.String())
	}
	if stdout.String() != "Start cancelled.\n" || stderr.String() != "" {
		t.Fatalf("stdout %q, stderr %q, want only \"Start cancelled.\"", stdout.String(), stderr.String())
	}
	if _, err := os.Stat(filepath.Join(root, "exam", ".session", "session.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("session.json exists or stat failed: %v", err)
	}
}

func TestBannerTimeLine(t *testing.T) {
	cases := []struct {
		snap session.Snapshot
		want string
	}{
		{session.Snapshot{Mode: session.ModePractice, Status: session.StatusRunning, RemainingMS: 90*60000 - 1}, "  Remaining: 90 minutes\n"},
		{session.Snapshot{Mode: session.ModeStrict, Status: session.StatusRunning, RemainingMS: 5 * 60000}, "  Remaining: 5 minutes\n"},
		{session.Snapshot{Mode: session.ModePractice, Status: session.StatusPaused, RemainingMS: 61 * 60000}, "  Remaining: 61 minutes (paused)\n"},
		{session.Snapshot{Mode: session.ModePractice, Status: session.StatusEnded}, "  Status:    ended\n"},
		{session.Snapshot{Mode: session.ModeStrict, Status: session.StatusEnded}, "  Status:    ended\n"},
		{session.Snapshot{Mode: session.ModeStrict, Status: session.StatusScoring}, "  Status:    ended\n"},
	}
	for _, c := range cases {
		if got := bannerTimeLine(c.snap); got != c.want {
			t.Errorf("bannerTimeLine(%s %s) = %q, want %q", c.snap.Mode, c.snap.Status, got, c.want)
		}
	}
}

func TestStoppedText(t *testing.T) {
	cases := []struct {
		snap session.Snapshot
		want string
	}{
		{session.Snapshot{Mode: session.ModePractice, Status: session.StatusPaused}, `The clock is paused. Run "./cks-dojo.sh 3 exam" to resume.`},
		{session.Snapshot{Mode: session.ModeStrict, Status: session.StatusRunning}, "The clock keeps running (strict mode)."},
		{session.Snapshot{Mode: session.ModePractice, Status: session.StatusEnded}, "The exam has ended."},
		{session.Snapshot{Mode: session.ModeStrict, Status: session.StatusEnded}, "The exam has ended."},
	}
	for _, c := range cases {
		if got := stoppedText(c.snap, "3"); got != c.want {
			t.Errorf("stoppedText(%s %s) = %q, want %q", c.snap.Mode, c.snap.Status, got, c.want)
		}
	}
}
