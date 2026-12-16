package term

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

const waitLimit = 5 * time.Second

// testSpec is a shell that reads no user config: bash without rc or profile
// files, a temp HOME and a fixed PATH.
func testSpec(t *testing.T) ShellSpec {
	t.Helper()
	home := t.TempDir()
	return ShellSpec{
		Path: "/bin/bash",
		Args: []string{"--norc", "--noprofile"},
		Dir:  home,
		Env: []string{
			"PATH=/usr/bin:/bin",
			"HOME=" + home,
			"HISTFILE=/dev/null",
			"INPUTRC=/dev/null",
			"TERM=xterm-256color",
			"PS1=$ ",
		},
	}
}

func allow() bool { return true }

func newTestManager(t *testing.T, spec ShellSpec, inputAllowed func() bool) *Manager {
	t.Helper()
	m := NewManager(spec, inputAllowed)
	t.Cleanup(m.Shutdown)
	return m
}

// attach attaches to a terminal and detaches at the end of the test.
func attach(t *testing.T, m *Manager, id int) ([]byte, <-chan []byte) {
	t.Helper()
	replay, live, detach, err := m.Attach(id)
	if err != nil {
		t.Fatalf("Attach(%d): %v", id, err)
	}
	t.Cleanup(detach)
	return replay, live
}

func write(t *testing.T, m *Manager, id int, s string) {
	t.Helper()
	if err := m.Write(id, []byte(s)); err != nil {
		t.Fatalf("Write(%d, %q): %v", id, s, err)
	}
}

// readUntil reads the live channel until the output contains marker or the
// wait limit ends. It returns all output it read.
func readUntil(t *testing.T, live <-chan []byte, marker string) string {
	t.Helper()
	var out []byte
	deadline := time.After(waitLimit)
	for {
		select {
		case chunk, ok := <-live:
			if !ok {
				t.Fatalf("live channel closed before %q; output: %q", marker, tail(out))
			}
			// Search only the new bytes plus an overlap, so a large output
			// does not slow the reader down.
			from := max(0, len(out)-len(marker)+1)
			out = append(out, chunk...)
			if bytes.Contains(out[from:], []byte(marker)) {
				return string(out)
			}
		case <-deadline:
			t.Fatalf("no %q within %s; output: %q", marker, waitLimit, tail(out))
		}
	}
}

func tail(b []byte) []byte {
	if len(b) > 500 {
		return b[len(b)-500:]
	}
	return b
}

// pidFrom finds "<prefix><digits>" in out and returns the number.
func pidFrom(t *testing.T, out, prefix string) int {
	t.Helper()
	m := regexp.MustCompile(regexp.QuoteMeta(prefix) + `(\d+)`).FindStringSubmatch(out)
	if m == nil {
		t.Fatalf("no %q in output %q", prefix, out)
	}
	pid, _ := strconv.Atoi(m[1])
	return pid
}

// alive reports whether a process exists. A zombie counts as alive, so
// waitGone polls until the parent has reaped it.
func alive(pid int) bool {
	return syscall.Kill(pid, 0) == nil
}

func waitGone(t *testing.T, pid int) {
	t.Helper()
	deadline := time.Now().Add(waitLimit)
	for alive(pid) {
		if time.Now().After(deadline) {
			t.Fatalf("process %d still runs", pid)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// children lists the direct child processes of pid.
func children(t *testing.T, pid int) []int {
	t.Helper()
	out, err := exec.Command("pgrep", "-P", strconv.Itoa(pid)).Output()
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() == 1 {
		return nil // no match
	}
	if err != nil {
		t.Fatalf("pgrep -P %d: %v", pid, err)
	}
	var pids []int
	for f := range strings.FieldsSeq(string(out)) {
		n, _ := strconv.Atoi(f)
		pids = append(pids, n)
	}
	return pids
}

func TestEcho(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, live := attach(t, m, 1)
	write(t, m, 1, "echo hello-$((1+1))\n")
	readUntil(t, live, "hello-2")
}

func TestStartsInDir(t *testing.T) {
	spec := testSpec(t)
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	spec.Dir = dir
	m := newTestManager(t, spec, allow)
	_, live := attach(t, m, 1)
	write(t, m, 1, "echo \"dir-[$(pwd)]\"\n")
	readUntil(t, live, "dir-["+dir+"]")
}

func TestReplayOnReattach(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, live, detach, err := m.Attach(1)
	if err != nil {
		t.Fatal(err)
	}
	write(t, m, 1, "echo first-$((40+2))\n")
	readUntil(t, live, "first-42")
	detach()
	detach() // idempotent
	select {
	case <-drain(live):
	case <-time.After(waitLimit):
		t.Fatal("live channel still open after detach")
	}

	replay, _ := attach(t, m, 1)
	if !bytes.Contains(replay, []byte("first-42")) {
		t.Fatalf("replay has no earlier output: %q", tail(replay))
	}
}

// drain discards buffered chunks and returns a channel that yields one
// value with ok=false once live is closed.
func drain(live <-chan []byte) <-chan []byte {
	done := make(chan []byte)
	go func() {
		for range live {
		}
		close(done)
	}()
	return done
}

func TestScrollbackCapped(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, live := attach(t, m, 1)
	write(t, m, 1, "head -c 1048576 /dev/zero | tr '\\0' x; echo; echo end-$((6*7))\n")
	readUntil(t, live, "end-42")

	replay, _ := attach(t, m, 1)
	if len(replay) > ScrollbackBytes {
		t.Fatalf("replay is %d bytes, limit %d", len(replay), ScrollbackBytes)
	}
	if len(replay) < ScrollbackBytes/2 {
		t.Fatalf("replay is only %d bytes", len(replay))
	}
	last := bytes.LastIndex(replay, []byte("end-42"))
	lastX := bytes.LastIndexByte(replay, 'x')
	if last < 0 || last < lastX {
		t.Fatalf("replay does not end with the marker: %q", tail(replay))
	}
}

func TestTwoClients(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, a := attach(t, m, 1)
	_, b := attach(t, m, 1)
	write(t, m, 1, "echo both-$((3*3))\n")
	readUntil(t, a, "both-9")
	readUntil(t, b, "both-9")
}

func TestSlowClientDoesNotBlock(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, slow := attach(t, m, 1) // never read until the end
	_, fast := attach(t, m, 1)
	write(t, m, 1, "head -c 2097152 /dev/zero | tr '\\0' y; echo; echo done-$((5+5))\n")
	readUntil(t, fast, "done-10")

	select {
	case <-drain(slow):
	case <-time.After(waitLimit):
		t.Fatal("slow client channel not closed")
	}
}

func TestInputGate(t *testing.T) {
	var allowed atomic.Bool
	m := newTestManager(t, testSpec(t), allowed.Load)
	_, live := attach(t, m, 1)

	write(t, m, 1, "echo blocked\n")
	allowed.Store(true)
	write(t, m, 1, "echo open-$((2+3))\n")
	out := readUntil(t, live, "open-5")
	if strings.Contains(out, "blocked") {
		t.Fatalf("gated input reached the shell: %q", out)
	}
}

func TestResize(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, live := attach(t, m, 1)
	if err := m.Resize(1, 100, 30); err != nil {
		t.Fatal(err)
	}
	write(t, m, 1, "echo \"size-[$(stty size)]\"\n")
	readUntil(t, live, "size-[30 100]")
}

func TestLimitAndClose(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	var changes atomic.Int32
	m.OnChange(func() { changes.Add(1) })

	for i := range MaxTerminals - 1 {
		id, err := m.Create()
		if err != nil {
			t.Fatalf("Create %d: %v", i+1, err)
		}
		if id != i+2 {
			t.Fatalf("Create %d gave id %d, want %d", i+1, id, i+2)
		}
	}
	if got, want := m.List(), []int{1, 2, 3, 4, 5, 6}; !slices.Equal(got, want) {
		t.Fatalf("List() = %v, want %v", got, want)
	}
	if _, err := m.Create(); !errors.Is(err, ErrLimit) {
		t.Fatalf("Create beyond the limit: %v, want ErrLimit", err)
	}
	if err := m.Close(1); !errors.Is(err, ErrFirstTerminal) {
		t.Fatalf("Close(1): %v, want ErrFirstTerminal", err)
	}
	if err := m.Close(99); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Close(99): %v, want ErrNotFound", err)
	}

	_, live := attach(t, m, 3)
	write(t, m, 3, "echo pid-$$-end-$((1+1))\n")
	pid := pidFrom(t, readUntil(t, live, "-end-2"), "pid-")
	if err := m.Close(3); err != nil {
		t.Fatalf("Close(3): %v", err)
	}
	if got, want := m.List(), []int{1, 2, 4, 5, 6}; !slices.Equal(got, want) {
		t.Fatalf("List() after Close(3) = %v, want %v", got, want)
	}
	waitGone(t, pid)
	if err := m.Write(3, []byte("x")); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Write to closed terminal: %v, want ErrNotFound", err)
	}

	id, err := m.Create()
	if err != nil || id != 7 {
		t.Fatalf("Create after Close = %d, %v; want 7 (ids are not reused)", id, err)
	}
	// 5 creates, 1 close, 1 create.
	if got := changes.Load(); got != 7 {
		t.Fatalf("OnChange ran %d times, want 7", got)
	}
}

func TestRestartAfterExit(t *testing.T) {
	m := newTestManager(t, testSpec(t), allow)
	_, live := attach(t, m, 1)
	write(t, m, 1, "exit\n")
	readUntil(t, live, "\r\n[shell exited, press a key to start a new one]\r\n")

	write(t, m, 1, "q") // starts a new shell, not sent to it
	write(t, m, 1, "echo again-$((1+2))\n")
	out := readUntil(t, live, "again-3")
	if strings.Contains(out, "qecho") {
		t.Fatalf("restart key reached the new shell: %q", out)
	}
}

func TestStartFailure(t *testing.T) {
	spec := testSpec(t)
	spec.Path = filepath.Join(t.TempDir(), "no-such-shell")
	m := newTestManager(t, spec, allow)
	replay, _ := attach(t, m, 1)
	if !bytes.Contains(replay, []byte("no-such-shell")) {
		t.Fatalf("replay has no start error: %q", replay)
	}
	if err := m.Write(1, []byte("x")); err == nil {
		t.Fatal("Write with a broken shell gave no error")
	}
}

func TestShutdownKillsShells(t *testing.T) {
	m := NewManager(testSpec(t), allow)
	if _, err := m.Create(); err != nil {
		t.Fatal(err)
	}

	// Terminal 1 runs a plain child. Terminal 2 runs a child that ignores
	// SIGHUP, so only SIGKILL ends it.
	cmds := map[int]string{
		1: "echo pid-$$-end-$((1+1)); sleep 300\n",
		2: "trap '' HUP; echo pid-$$-end-$((1+1)); sleep 300\n",
	}
	var pids []int
	for id, cmd := range cmds {
		_, live := attach(t, m, id)
		write(t, m, id, cmd)
		shell := pidFrom(t, readUntil(t, live, "-end-2"), "pid-")
		pids = append(pids, shell)
		deadline := time.Now().Add(waitLimit)
		for {
			kids := children(t, shell)
			if len(kids) > 0 {
				pids = append(pids, kids...)
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("terminal %d: sleep did not start", id)
			}
			time.Sleep(20 * time.Millisecond)
		}
	}

	m.Shutdown()
	m.Shutdown() // idempotent

	for _, pid := range pids {
		waitGone(t, pid)
	}
	if kids := children(t, os.Getpid()); len(kids) > 0 {
		t.Fatalf("child processes remain: %v", kids)
	}
	if _, err := m.Create(); err == nil {
		t.Fatal("Create after Shutdown gave no error")
	}
}

func TestAttachIsAtomic(t *testing.T) {
	// Many attaches during heavy output: replay plus live must form one
	// unbroken stream, so the counter lines must be in order with no gap.
	// A client that falls 256 chunks behind is dropped by design. On a slow
	// machine this happens often, so a reader attaches again, like the browser.
	m := newTestManager(t, testSpec(t), allow)
	replay, live, detach, err := m.Attach(1)
	if err != nil {
		t.Fatal(err)
	}
	write(t, m, 1, "i=0; while [ $i -lt 3000 ]; do echo \"n=$i\"; i=$((i+1)); done; echo fin-$((9*9))\n")

	var wg sync.WaitGroup
	errs := make(chan error, 21)
	wg.Go(func() {
		if err := followToEnd(m, 1, "fin-81", replay, live, detach); err != nil {
			errs <- fmt.Errorf("first attach: %w", err)
		}
	})
	for range 20 {
		wg.Go(func() {
			if err := followToEnd(m, 1, "fin-81", nil, nil, nil); err != nil {
				errs <- err
			}
		})
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
}

// followToEnd reads attaches of terminal id until one shows marker. It starts
// with the given attach, if any, and attaches again after a drop. The counter
// sequence of every attach must be unbroken, also of one that was dropped.
func followToEnd(m *Manager, id int, marker string, replay []byte, live <-chan []byte, detach func()) error {
	deadline := time.After(waitLimit)
	for range 100 {
		if live == nil {
			var err error
			if replay, live, detach, err = m.Attach(id); err != nil {
				return err
			}
		}
		out, complete, err := readAttach(replay, live, marker, deadline)
		detach()
		if err != nil {
			return err
		}
		if err := checkSequence(out, complete); err != nil {
			return err
		}
		if complete {
			return nil
		}
		live = nil
	}
	return fmt.Errorf("dropped 100 times before %q", marker)
}

// readAttach collects replay and live output until marker. complete is false
// when the manager dropped the client first.
func readAttach(replay []byte, live <-chan []byte, marker string, deadline <-chan time.Time) (out []byte, complete bool, err error) {
	out = append([]byte(nil), replay...)
	for !bytes.Contains(out, []byte(marker)) {
		select {
		case chunk, ok := <-live:
			if !ok {
				return out, false, nil
			}
			out = append(out, chunk...)
		case <-deadline:
			return out, false, fmt.Errorf("no %q within %s", marker, waitLimit)
		}
	}
	return out, true, nil
}

// checkSequence asserts that the "n=<i>" lines count up by one. A complete
// stream must end with the last counter.
func checkSequence(out []byte, complete bool) error {
	prev := -1
	for _, m := range regexp.MustCompile(`n=(\d+)\r\n`).FindAllSubmatch(out, -1) {
		n, _ := strconv.Atoi(string(m[1]))
		if prev >= 0 && n != prev+1 {
			return fmt.Errorf("n=%d follows n=%d", n, prev)
		}
		prev = n
	}
	if complete && prev != 2999 {
		return fmt.Errorf("last counter %d, want 2999", prev)
	}
	return nil
}
