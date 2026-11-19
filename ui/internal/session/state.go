// Package session holds the exam session state, its file on disk and the
// process lock that guarantees one server per session directory.
package session

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"cks-dojo/ui/internal/scoring"
)

type Mode string

const (
	ModePractice Mode = "practice"
	ModeStrict   Mode = "strict"
)

type Status string

const (
	StatusRunning Status = "running"
	StatusPaused  Status = "paused"
	StatusScoring Status = "scoring"
	StatusEnded   Status = "ended"
)

type EndReason string

const (
	EndUser    EndReason = "user"
	EndTimeout EndReason = "timeout"
)

const (
	stateFileName = "session.json"
	lockFileName  = "lock"
	stateVersion  = 1
)

// State is the content of session.json.
type State struct {
	Version        int             `json:"version"`
	ExamID         string          `json:"exam_id"`
	ExamNumber     string          `json:"exam_number"`
	Questions      int             `json:"questions"`
	Mode           Mode            `json:"mode"`
	Status         Status          `json:"status"`
	StartedAt      time.Time       `json:"started_at"`
	DurationMS     int64           `json:"duration_ms"`
	ElapsedMS      int64           `json:"elapsed_ms"`
	RunningSince   *time.Time      `json:"running_since"`
	LastHeartbeat  time.Time       `json:"last_heartbeat"`
	Current        int             `json:"current"`
	Visited        []int           `json:"visited"`
	Flagged        []int           `json:"flagged"`
	EndedAt        *time.Time      `json:"ended_at"`
	EndReason      EndReason       `json:"end_reason,omitempty"`
	ResultRevealed bool            `json:"result_revealed"`
	Result         *scoring.Result `json:"result"`
}

var (
	ErrNoSession  = errors.New("no session")
	ErrUnreadable = errors.New("session file unreadable")
	ErrLocked     = errors.New("session locked by another process")
)

// Peek reads the state without a lock. Used by the launcher. It never
// changes or deletes the file. It returns ErrNoSession when no file exists,
// and an error that wraps ErrUnreadable and holds the path when the file is
// broken or invalid.
func Peek(dir string) (State, error) {
	path := filepath.Join(dir, stateFileName)
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return State{}, ErrNoSession
	}
	if err != nil {
		return State{}, fmt.Errorf("%w: %s: %w", ErrUnreadable, path, err)
	}
	var s State
	if err := json.Unmarshal(raw, &s); err != nil {
		return State{}, fmt.Errorf("%w: %s: %w", ErrUnreadable, path, err)
	}
	if err := validate(s); err != nil {
		return State{}, fmt.Errorf("%w: %s: %w", ErrUnreadable, path, err)
	}
	return s, nil
}

// save writes the state atomically: temp file in the same directory, then
// rename. The directory gets mode 0700 and the file mode 0600. An invalid
// state is refused and the file stays as it is.
func save(dir string, s State) error {
	if err := validate(s); err != nil {
		return fmt.Errorf("refuse to save invalid session state: %w", err)
	}
	if err := makeDir(dir); err != nil {
		return err
	}
	if s.Visited == nil {
		s.Visited = []int{}
	}
	if s.Flagged == nil {
		s.Flagged = []int{}
	}
	raw, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, stateFileName+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	fail := func(err error) error {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		return fail(err)
	}
	if _, err := tmp.Write(append(raw, '\n')); err != nil {
		return fail(err)
	}
	if err := tmp.Sync(); err != nil {
		return fail(err)
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, filepath.Join(dir, stateFileName)); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

// makeDir creates dir with mode 0700 and tightens an existing dir with a
// looser mode.
func makeDir(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	return os.Chmod(dir, 0o700) //nolint:gosec // G302: a directory needs the x bit
}

// validate checks the invariants of a state read from disk.
func validate(s State) error {
	if s.Version != stateVersion {
		return fmt.Errorf("unsupported version %d", s.Version)
	}
	if s.ExamID == "" || s.ExamNumber == "" {
		return errors.New("exam_id and exam_number must not be empty")
	}
	if s.Questions < 1 {
		return fmt.Errorf("questions = %d, want at least 1", s.Questions)
	}
	if s.Current < 1 || s.Current > s.Questions {
		return fmt.Errorf("current = %d, want 1..%d", s.Current, s.Questions)
	}
	for _, n := range s.Visited {
		if n < 1 || n > s.Questions {
			return fmt.Errorf("visited entry %d, want 1..%d", n, s.Questions)
		}
	}
	for _, n := range s.Flagged {
		if n < 1 || n > s.Questions {
			return fmt.Errorf("flagged entry %d, want 1..%d", n, s.Questions)
		}
	}
	switch s.Mode {
	case ModePractice, ModeStrict:
	default:
		return fmt.Errorf("unknown mode %q", s.Mode)
	}
	switch s.Status {
	case StatusRunning, StatusPaused, StatusScoring, StatusEnded:
	default:
		return fmt.Errorf("unknown status %q", s.Status)
	}
	if s.DurationMS <= 0 {
		return fmt.Errorf("duration_ms = %d, want above 0", s.DurationMS)
	}
	if s.ElapsedMS < 0 {
		return fmt.Errorf("elapsed_ms = %d, want 0 or more", s.ElapsedMS)
	}
	return nil
}

// Lock takes an exclusive flock on <dir>/lock and writes the PID into it.
// A held lock gives an error that wraps ErrLocked and holds the other PID.
// The lock file stays on disk after unlock, so lock holders never race on
// a deleted file.
func Lock(dir string) (unlock func(), err error) {
	if err := makeDir(dir); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, lockFileName)
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		holder := lockPID(path)
		_ = f.Close()
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return nil, fmt.Errorf("%w (pid %s)", ErrLocked, holder)
		}
		return nil, err
	}
	release := func() {
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		_ = f.Close()
	}
	if err := f.Truncate(0); err != nil {
		release()
		return nil, err
	}
	if _, err := f.WriteAt([]byte(strconv.Itoa(os.Getpid())+"\n"), 0); err != nil {
		release()
		return nil, err
	}
	return release, nil
}

// Holder reports whether another process holds the lock of Lock, and its PID
// ("unknown" when the lock file holds none). It tries the lock without
// blocking and releases it at once. It never creates or changes a file, so
// a missing lock file means no holder.
func Holder(dir string) (pid string, held bool, err error) {
	path := filepath.Join(dir, lockFileName)
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	defer func() { _ = f.Close() }()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return lockPID(path), true, nil
		}
		return "", false, err
	}
	_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
	return "", false, nil
}

// lockPID returns the PID in the lock file, or "unknown".
func lockPID(path string) string {
	if raw, err := os.ReadFile(path); err == nil {
		if p := strings.TrimSpace(string(raw)); p != "" {
			return p
		}
	}
	return "unknown"
}
