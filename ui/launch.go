package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"cks-dojo/ui/internal/exam"
	"cks-dojo/ui/internal/scoring"
	"cks-dojo/ui/internal/server"
	"cks-dojo/ui/internal/session"
	"cks-dojo/ui/internal/shellenv"
	"cks-dojo/ui/internal/term"
	"cks-dojo/ui/web"
)

const (
	scoringTimeout  = 15 * time.Minute
	probeTimeout    = 10 * time.Second
	shutdownTimeout = 2 * time.Second
	tickInterval    = time.Second
)

type serveOptions struct {
	repoRoot, exam           string
	strict, forceNew, noOpen bool
	port                     int
	duration                 int // minutes, 0 means EXAM_DURATION
}

type action int

const (
	actNew action = iota
	actResume
)

func sessionDir(repoRoot string) string {
	return filepath.Join(repoRoot, "exam", ".session")
}

// decide implements the "Existing session" table of the spec for the CLI
// column. peek and peekErr come from session.Peek.
func decide(peek session.State, peekErr error, examNumber string, forceNew bool) (action, error) {
	switch {
	case errors.Is(peekErr, session.ErrNoSession):
		return actNew, nil
	case peekErr != nil:
		if forceNew {
			return actNew, nil
		}
		return 0, fmt.Errorf("%w; use --new to discard it", peekErr)
	case forceNew:
		return actNew, nil
	case peek.ExamNumber != examNumber:
		return 0, fmt.Errorf("a session of exam %s exists; use --new to discard it", peek.ExamNumber)
	}
	return actResume, nil
}

// statusLine is the one line that "status" prints for cks-dojo.sh.
func statusLine(peek session.State, peekErr error, now time.Time) string {
	switch {
	case errors.Is(peekErr, session.ErrNoSession):
		return "none"
	case peekErr != nil:
		return "unreadable " + unreadablePath(peekErr)
	case peek.Status == session.StatusEnded, peek.Status == session.StatusScoring:
		// A session found in status scoring had a crash during scoring. A
		// resume shows it as ended.
		return "ended " + peek.ExamNumber
	}
	return fmt.Sprintf("active %s %s %d", peek.ExamNumber, peek.Mode, ceilMinutes(remainingAt(peek, now).Milliseconds()))
}

// remainingAt is the time left of an active session as a resume would see
// it: strict counts wall-clock time from the start, practice counts the
// elapsed time plus a running span up to the last heartbeat (the rule of
// session.Open after a crash).
func remainingAt(st session.State, now time.Time) time.Duration {
	duration := time.Duration(st.DurationMS) * time.Millisecond
	var left time.Duration
	if st.Mode == session.ModeStrict {
		left = st.StartedAt.Add(duration).Sub(now)
	} else {
		left = duration - time.Duration(st.ElapsedMS)*time.Millisecond
		if st.RunningSince != nil {
			left -= max(0, st.LastHeartbeat.Sub(*st.RunningSince))
		}
	}
	return max(0, left)
}

// ceilMinutes rounds milliseconds up to whole minutes.
func ceilMinutes(ms int64) int64 {
	const minute = int64(time.Minute / time.Millisecond)
	return (max(0, ms) + minute - 1) / minute
}

// unreadablePath returns the path of the session file from an
// ErrUnreadable error of session.Peek ("<msg>: <path>: <detail>"). The path
// always ends in /session.json.
func unreadablePath(err error) string {
	s := strings.TrimPrefix(err.Error(), session.ErrUnreadable.Error()+": ")
	if i := strings.Index(s, "/session.json: "); i >= 0 {
		return s[:i+len("/session.json")]
	}
	return s
}

var lockPIDRe = regexp.MustCompile(`\(pid ([^)]*)\)`)

// lockHolder returns the PID from an ErrLocked error of session.Lock.
func lockHolder(err error) string {
	if m := lockPIDRe.FindStringSubmatch(err.Error()); m != nil {
		return m[1]
	}
	return "unknown"
}

func browserCommand(goos string) (string, error) {
	switch goos {
	case "darwin":
		return "open", nil
	case "linux":
		return "xdg-open", nil
	}
	return "", fmt.Errorf("no browser opener for %s", goos)
}

// openBrowser opens url in the default browser (darwin: open, linux:
// xdg-open) and returns when the opener exits.
func openBrowser(url string) error {
	cmd, err := openerCommand(url)
	if err != nil {
		return err
	}
	return cmd.Run()
}

func openerCommand(url string) (*exec.Cmd, error) {
	name, err := browserCommand(runtime.GOOS)
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(name, url)
	// Own session: on Linux, xdg-open can start the browser as its child,
	// and a Ctrl-C in the server terminal must not reach the browser.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	return cmd, nil
}

// bannerTimeLine is the line of the start banner about the clock.
func bannerTimeLine(s session.Snapshot) string {
	switch s.Status {
	case session.StatusEnded, session.StatusScoring:
		return "  Status:    ended\n"
	case session.StatusPaused:
		return fmt.Sprintf("  Remaining: %d minutes (paused)\n", ceilMinutes(s.RemainingMS))
	}
	return fmt.Sprintf("  Remaining: %d minutes\n", ceilMinutes(s.RemainingMS))
}

// stoppedText explains the clock after the server stopped.
func stoppedText(s session.Snapshot, examNumber string) string {
	switch {
	case s.Status == session.StatusEnded, s.Status == session.StatusScoring:
		return "The exam has ended."
	case s.Mode == session.ModeStrict:
		return "The clock keeps running (strict mode)."
	}
	return fmt.Sprintf("The clock is paused. Run \"./cks-dojo.sh %s exam\" to resume.", examNumber)
}

// console writes to the server terminal. One mutex keeps lines whole when
// the session, the HTTP handlers and the main goroutine write at once.
type console struct {
	mu sync.Mutex
	w  io.Writer
}

func (c *console) print(s string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	_, _ = io.WriteString(c.w, s)
}

// logf writes one session event with a HH:MM:SS prefix. The session calls
// it under its lock, so it must not call back into the session.
func (c *console) logf(format string, args ...any) {
	c.print(time.Now().Format("15:04:05") + " " + fmt.Sprintf(format, args...) + "\n")
}

// status prints one line for cks-dojo.sh: "locked <pid>" when another
// process holds the session lock, else the statusLine. It changes no file.
func status(repoRoot string, stdout io.Writer) int {
	if pid, held, err := session.Holder(sessionDir(repoRoot)); err == nil && held {
		_, _ = fmt.Fprintln(stdout, "locked "+pid)
		return 0
	}
	st, err := session.Peek(sessionDir(repoRoot))
	_, _ = fmt.Fprintln(stdout, statusLine(st, err, session.SystemClock{}.Now()))
	return 0
}

// serve runs the exam session until SIGINT, SIGTERM or SIGHUP (a closed
// terminal window).
func serve(o serveOptions, stdout, stderr io.Writer) int {
	ctx, stopSignals := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stopSignals()
	return serveContext(ctx, stopSignals, o, stdout, stderr)
}

// serveContext is serve with the signal context. ctx ends on the first
// signal. stopSignals restores the default signal action, so a second
// signal during the shutdown ends the process at once.
func serveContext(ctx context.Context, stopSignals func(), o serveOptions, stdout, stderr io.Writer) int {
	out := &console{w: stdout}
	errOut := &console{w: stderr}
	cancelled := func() int {
		out.print("Start cancelled.\n")
		return 0
	}
	// fail reports a failed startup step. A step that failed because of a
	// signal is a cancelled start, not an error.
	fail := func(format string, args ...any) int {
		if ctx.Err() != nil {
			return cancelled()
		}
		errOut.print(fmt.Sprintf(format, args...) + "\n")
		return 1
	}

	ex, err := exam.Load(ctx, o.repoRoot, o.exam)
	if err != nil {
		return fail("Error: %v", err)
	}
	profile := ex.Config.MinikubeProfile
	dir := sessionDir(o.repoRoot)

	release, err := session.Lock(dir)
	if errors.Is(err, session.ErrLocked) {
		return fail("Another cks-dojo-ui process (PID %s) uses this session.", lockHolder(err))
	}
	if err != nil {
		return fail("Error: lock the session: %v", err)
	}
	unlock := sync.OnceFunc(release)
	defer unlock()

	peek, peekErr := session.Peek(dir)
	act, err := decide(peek, peekErr, o.exam, o.forceNew)
	if err != nil {
		return fail("Error: %v", err)
	}
	if act == actResume && (o.strict || o.duration > 0) {
		out.print(fmt.Sprintf("Resuming the existing %s session. --strict and --duration apply only to a new session.\n", peek.Mode))
	}

	runner := scoring.Runner{
		ExamDir:      ex.Dir,
		Profile:      profile,
		LogPath:      filepath.Join(dir, "scoring.log"),
		Timeout:      scoringTimeout,
		ProbeTimeout: probeTimeout,
	}
	if err := runner.Probe(ctx); err != nil {
		if act == actNew {
			return fail("Cluster '%s' does not answer. Start it and run setup first (see PREREQUISITES.md).\n  %v", profile, err)
		}
		errOut.print(fmt.Sprintf("Warning: cluster '%s' does not answer. The session resumes, but kubectl and scoring fail until the cluster runs.\n  %v\n", profile, err))
	}

	prep, err := shellenv.Prepare(ctx, dir, o.repoRoot, profile, act == actNew)
	if err != nil {
		return fail("Error: %v", err)
	}
	for _, w := range prep.Warnings {
		errOut.print("Warning: " + w + "\n")
	}

	// Listen before the session starts, so a port in use does not discard
	// an old session or start a strict clock.
	ln, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(o.port)))
	if err != nil {
		return fail("Cannot listen on 127.0.0.1:%d: %v", o.port, err)
	}
	defer func() { _ = ln.Close() }()
	port := ln.Addr().(*net.TCPAddr).Port
	token, err := server.NewToken()
	if err != nil {
		return fail("Error: %v", err)
	}

	// Some steps above go on after a cancelled context (a resume only warns
	// about a failed probe). Do not start or open the session then.
	if ctx.Err() != nil {
		return cancelled()
	}
	sess, err := startSession(o, act, ex, session.Options{Dir: dir, Scorer: runner, Logf: out.logf})
	if err != nil {
		if errors.Is(err, session.ErrUnreadable) {
			return fail("Error: %v; use --new to discard it", err)
		}
		return fail("Error: %v", err)
	}
	terms := term.NewManager(prep.Spec, sess.InputAllowed)

	baseCtx, cancelBase := context.WithCancel(context.Background())
	defer cancelBase()
	srv := &http.Server{
		Handler: server.New(server.Deps{
			Exam: ex, Session: sess, Terms: terms,
			Token: token, Port: port, Static: web.FS, Logf: out.logf,
		}),
		ReadHeaderTimeout:            10 * time.Second,
		IdleTimeout:                  120 * time.Second,
		DisableGeneralOptionsHandler: true,
		// Cancelled on shutdown, so open event streams and WebSockets end.
		BaseContext: func(net.Listener) context.Context { return baseCtx },
	}
	serveErr := make(chan error, 1)
	go func() { serveErr <- srv.Serve(ln) }()

	url := fmt.Sprintf("http://127.0.0.1:%d/?token=%s", port, token)
	snap := sess.Snapshot()
	out.print(fmt.Sprintf("CKS Dojo exam session\n"+
		"  Exam:      %s\n"+
		"  Mode:      %s\n"+
		"%s"+
		"  URL:       %s\n"+
		"Press Ctrl-C to stop the session.\n",
		ex.Config.Name, snap.Mode, bannerTimeLine(snap), url))

	if !o.noOpen {
		go func() {
			if openBrowser(url) != nil {
				out.print("Could not open a browser. Open the URL above.\n")
			}
		}()
	}

	stopTicks := make(chan struct{})
	ticksDone := make(chan struct{})
	go func() {
		defer close(ticksDone)
		t := time.NewTicker(tickInterval)
		defer t.Stop()
		for {
			select {
			case <-stopTicks:
				return
			case <-t.C:
				sess.Tick()
			}
		}
	}()

	code := 0
	select {
	case <-ctx.Done():
		stopSignals()
	case err := <-serveErr:
		errOut.print(fmt.Sprintf("Error: HTTP server: %v\n", err))
		code = 1
	}

	close(stopTicks)
	<-ticksDone
	cancelBase()
	shutdownCtx, cancelShutdown := context.WithTimeout(context.Background(), shutdownTimeout)
	_ = srv.Shutdown(shutdownCtx)
	cancelShutdown()
	_ = srv.Close()
	// Save the session (the practice clock pauses) before the slow stop of
	// the shells.
	sess.Shutdown()
	terms.Shutdown()
	unlock()
	out.print("Session stopped. " + stoppedText(sess.Snapshot(), ex.Number) + "\n")
	return code
}

// startSession creates a new session or opens the existing one.
func startSession(o serveOptions, act action, ex *exam.Exam, opts session.Options) (*session.Manager, error) {
	if act == actResume {
		return session.Open(opts, len(ex.Questions))
	}
	// A new session must not show the scoring log or the shell history of the old one.
	if err := os.Remove(filepath.Join(opts.Dir, "scoring.log")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("remove the old scoring log: %w", err)
	}
	if err := os.Remove(filepath.Join(opts.Dir, "bash_history")); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("remove the old bash history: %w", err)
	}
	mode := session.ModePractice
	if o.strict {
		mode = session.ModeStrict
	}
	minutes := ex.Config.DurationMinutes
	if o.duration > 0 {
		minutes = o.duration
	}
	return session.Create(opts, session.NewParams{
		ExamID:     ex.Config.ID,
		ExamNumber: ex.Number,
		Mode:       mode,
		Duration:   time.Duration(minutes) * time.Minute,
		Questions:  len(ex.Questions),
	})
}
