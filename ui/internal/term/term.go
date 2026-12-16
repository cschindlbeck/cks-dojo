// Package term runs the shells behind the browser terminals. Each terminal is
// one shell process on a PTY. It keeps the last ScrollbackBytes of output for
// clients that attach later, and many clients can attach at once.
package term

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"slices"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/creack/pty"
)

const (
	MaxTerminals    = 6
	ScrollbackBytes = 512 * 1024

	clientBuffer = 256 // chunks a client can fall behind before it is dropped
	readBuffer   = 32 * 1024
	initialCols  = 80
	initialRows  = 24

	// hangupWait is how long a shell gets to end after SIGHUP before SIGKILL.
	hangupWait = 2 * time.Second
	// drainWait is how long the reader gets to read the last output after
	// the shell has ended. A background process that keeps the PTY open
	// cannot hold up the exit message for longer than this.
	drainWait = time.Second

	exitMessage = "\r\n[shell exited, press a key to start a new one]\r\n"
)

var (
	ErrLimit         = fmt.Errorf("terminal limit of %d reached", MaxTerminals)
	ErrNotFound      = errors.New("terminal not found")
	ErrFirstTerminal = errors.New("terminal 1 cannot be closed")
	ErrClosed        = errors.New("terminal manager is shut down")
)

type ShellSpec struct {
	Path string   // bash binary
	Args []string // for example ["--rcfile", "<path>", "-i"]
	Dir  string
	Env  []string
}

// Manager owns all terminals of one server process. Terminal ids start at 1
// and count up. A closed id is not used again.
type Manager struct {
	spec         ShellSpec
	inputAllowed func() bool

	mu       sync.Mutex
	terms    map[int]*terminal
	nextID   int
	onChange []func()
	closed   bool
}

// NewManager starts terminal 1. If its shell cannot start, terminal 1 still
// exists: its output holds the error and the next Write tries again.
func NewManager(spec ShellSpec, inputAllowed func() bool) *Manager {
	m := &Manager{
		spec:         spec,
		inputAllowed: inputAllowed,
		terms:        map[int]*terminal{},
		nextID:       2,
	}
	t := newTerminal(spec)
	if err := t.start(); err != nil {
		t.emitLocked(startFailure(err))
	}
	m.terms[1] = t
	return m
}

// Create starts a new terminal and returns its id.
func (m *Manager) Create() (int, error) {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return 0, ErrClosed
	}
	if len(m.terms) >= MaxTerminals {
		m.mu.Unlock()
		return 0, ErrLimit
	}
	t := newTerminal(m.spec)
	if err := t.start(); err != nil {
		m.mu.Unlock()
		return 0, err
	}
	id := m.nextID
	m.nextID++
	m.terms[id] = t
	callbacks := slices.Clone(m.onChange)
	m.mu.Unlock()

	runAll(callbacks)
	return id, nil
}

// Close ends the shell of a terminal and removes the terminal. It returns
// after the shell has ended (at most hangupWait plus drainWait).
func (m *Manager) Close(id int) error {
	if id == 1 {
		return ErrFirstTerminal
	}
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return ErrClosed
	}
	t, ok := m.terms[id]
	if !ok {
		m.mu.Unlock()
		return ErrNotFound
	}
	delete(m.terms, id)
	callbacks := slices.Clone(m.onChange)
	m.mu.Unlock()

	runAll(callbacks)
	t.close()
	return nil
}

// List returns the ids of all terminals in ascending order.
func (m *Manager) List() []int {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil
	}
	ids := make([]int, 0, len(m.terms))
	for id := range m.terms {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	return ids
}

// Attach returns the scrollback and a live channel. The channel is closed when
// the client is too slow (its 256-chunk buffer is full) or on detach.
// No output is lost or repeated between replay and the first live chunk.
// Receivers must not modify the chunks: all clients share them.
func (m *Manager) Attach(id int) (replay []byte, live <-chan []byte, detach func(), err error) {
	t, err := m.get(id)
	if err != nil {
		return nil, nil, nil, err
	}
	return t.attach()
}

// Write sends input to the shell. When inputAllowed() is false, the bytes are
// dropped. When the shell has exited, Write starts a new shell and drops the
// bytes. If that start fails, the error goes to the output and Write returns it.
func (m *Manager) Write(id int, p []byte) error {
	t, err := m.get(id)
	if err != nil {
		return err
	}
	if !m.inputAllowed() {
		return nil
	}
	return t.write(p)
}

// Resize sets the PTY size. A shell started later in the same terminal gets
// the same size.
func (m *Manager) Resize(id int, cols, rows uint16) error {
	t, err := m.get(id)
	if err != nil {
		return err
	}
	return t.resize(cols, rows)
}

// OnChange registers f. It runs when the terminal list changes, without the
// manager lock held.
func (m *Manager) OnChange(f func()) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.onChange = append(m.onChange, f)
}

// Shutdown ends all shells: SIGHUP, up to 2 s wait, then SIGKILL. It closes
// all live channels. Later calls do nothing.
func (m *Manager) Shutdown() {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return
	}
	m.closed = true
	terms := m.terms
	m.terms = map[int]*terminal{}
	m.mu.Unlock()

	var wg sync.WaitGroup
	for _, t := range terms {
		wg.Go(t.close)
	}
	wg.Wait()
}

func (m *Manager) get(id int) (*terminal, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil, ErrClosed
	}
	t, ok := m.terms[id]
	if !ok {
		return nil, ErrNotFound
	}
	return t, nil
}

func runAll(fs []func()) {
	for _, f := range fs {
		f()
	}
}

func startFailure(err error) []byte {
	return fmt.Appendf(nil, "\r\n[shell failed to start: %v, press a key to try again]\r\n", err)
}

// terminal is one PTY slot. Its shell can end and be started again.
type terminal struct {
	spec ShellSpec

	mu         sync.Mutex
	sh         *shell // nil while no shell runs
	scrollback []byte
	clients    map[chan []byte]struct{}
	cols, rows uint16
	closed     bool
}

// shell is one running shell process.
type shell struct {
	cmd      *exec.Cmd
	ptmx     *os.File
	exited   chan struct{} // closed when the process has ended
	readDone chan struct{} // closed when the PTY reader has stopped
	done     chan struct{} // closed when the terminal no longer uses this shell
}

func newTerminal(spec ShellSpec) *terminal {
	return &terminal{
		spec:    spec,
		clients: map[chan []byte]struct{}{},
		cols:    initialCols,
		rows:    initialRows,
	}
}

// start runs a new shell. The caller holds t.mu or owns t exclusively.
func (t *terminal) start() error {
	cmd := exec.Command(t.spec.Path, t.spec.Args...)
	cmd.Dir = t.spec.Dir
	cmd.Env = t.spec.Env
	// StartWithSize puts the shell in a new session with the PTY as its
	// controlling terminal, so the shell leads its own process group.
	ptmx, err := pty.StartWithSize(cmd, &pty.Winsize{Cols: t.cols, Rows: t.rows})
	if err != nil {
		return err
	}
	sh := &shell{
		cmd:      cmd,
		ptmx:     ptmx,
		exited:   make(chan struct{}),
		readDone: make(chan struct{}),
		done:     make(chan struct{}),
	}
	t.sh = sh
	go t.read(sh)
	go t.wait(sh)
	return nil
}

// read copies PTY output to the scrollback and the clients until the PTY
// reports an error (the shell side is closed).
func (t *terminal) read(sh *shell) {
	defer close(sh.readDone)
	buf := make([]byte, readBuffer)
	for {
		n, err := sh.ptmx.Read(buf)
		if n > 0 {
			t.mu.Lock()
			if t.sh == sh {
				t.emitLocked(buf[:n])
			}
			t.mu.Unlock()
		}
		if err != nil {
			return
		}
	}
}

// wait reaps the shell, lets the reader drain, then frees the PTY and
// writes the exit message.
func (t *terminal) wait(sh *shell) {
	_ = sh.cmd.Wait()
	close(sh.exited)
	select {
	case <-sh.readDone:
	case <-time.After(drainWait):
	}
	t.mu.Lock()
	_ = sh.ptmx.Close()
	if t.sh == sh {
		t.sh = nil
		if !t.closed {
			t.emitLocked([]byte(exitMessage))
		}
	}
	t.mu.Unlock()
	close(sh.done)
}

// emitLocked appends output to the scrollback and sends it to all clients.
// A client whose buffer is full is dropped, so the reader never blocks.
func (t *terminal) emitLocked(p []byte) {
	chunk := slices.Clone(p)
	t.scrollback = append(t.scrollback, chunk...)
	// Trim only when the buffer is twice the limit, so trimming copies
	// at most once per ScrollbackBytes of output.
	if len(t.scrollback) >= 2*ScrollbackBytes {
		t.scrollback = slices.Clone(t.scrollback[len(t.scrollback)-ScrollbackBytes:])
	}
	for ch := range t.clients {
		select {
		case ch <- chunk:
		default:
			delete(t.clients, ch)
			close(ch)
		}
	}
}

func (t *terminal) attach() ([]byte, <-chan []byte, func(), error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.closed {
		return nil, nil, nil, ErrNotFound
	}
	replay := t.scrollback
	if len(replay) > ScrollbackBytes {
		replay = replay[len(replay)-ScrollbackBytes:]
	}
	replay = slices.Clone(replay)
	ch := make(chan []byte, clientBuffer)
	t.clients[ch] = struct{}{}
	detach := func() {
		t.mu.Lock()
		defer t.mu.Unlock()
		if _, ok := t.clients[ch]; ok {
			delete(t.clients, ch)
			close(ch)
		}
	}
	return replay, ch, detach, nil
}

func (t *terminal) write(p []byte) error {
	t.mu.Lock()
	if t.closed {
		t.mu.Unlock()
		return ErrNotFound
	}
	sh := t.sh
	if sh == nil {
		err := t.start()
		if err != nil {
			t.emitLocked(startFailure(err))
		}
		t.mu.Unlock()
		return err
	}
	t.mu.Unlock()

	// Write without the lock: a shell that does not read its input must not
	// stop the output side.
	if _, err := sh.ptmx.Write(p); err != nil {
		select {
		case <-sh.exited:
			return nil // the shell ended meanwhile, the input is lost
		default:
			return err
		}
	}
	return nil
}

func (t *terminal) resize(cols, rows uint16) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.closed {
		return ErrNotFound
	}
	t.cols, t.rows = cols, rows
	if t.sh == nil {
		return nil
	}
	return pty.Setsize(t.sh.ptmx, &pty.Winsize{Cols: cols, Rows: rows})
}

// close ends the shell and closes all live channels. It returns when the
// shell process has ended.
func (t *terminal) close() {
	t.mu.Lock()
	t.closed = true
	for ch := range t.clients {
		delete(t.clients, ch)
		close(ch)
	}
	sh := t.sh
	t.mu.Unlock()
	if sh != nil {
		sh.stop()
	}
}

// stop sends SIGHUP to the shell's process group and to the foreground
// process group of the PTY (a job such as vim runs in its own group). After
// hangupWait it sends SIGKILL to both groups.
func (sh *shell) stop() {
	pid := sh.cmd.Process.Pid
	groups := []int{pid}
	if fg, err := foregroundGroup(sh.ptmx); err == nil && fg > 0 && fg != pid {
		groups = append(groups, fg)
	}
	signalGroups(groups, syscall.SIGHUP)
	select {
	case <-sh.exited:
	case <-time.After(hangupWait):
	}
	signalGroups(groups, syscall.SIGKILL)
	<-sh.done
}

func signalGroups(groups []int, sig syscall.Signal) {
	for _, g := range groups {
		_ = syscall.Kill(-g, sig) // ESRCH: the group has already ended
	}
}

// foregroundGroup returns the foreground process group of the PTY.
func foregroundGroup(ptmx *os.File) (int, error) {
	conn, err := ptmx.SyscallConn()
	if err != nil {
		return 0, err
	}
	var pgrp int32
	var errno syscall.Errno
	err = conn.Control(func(fd uintptr) {
		// TIOCGPGRP needs a pointer to an int32 in a raw ioctl.
		_, _, errno = syscall.Syscall(syscall.SYS_IOCTL, fd, uintptr(syscall.TIOCGPGRP), uintptr(unsafe.Pointer(&pgrp))) //nolint:gosec // G103: no safe API for ioctl
	})
	if err != nil {
		return 0, err
	}
	if errno != 0 {
		return 0, errno
	}
	return int(pgrp), nil
}
