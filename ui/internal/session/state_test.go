package session

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"

	"cks-dojo/ui/internal/scoring"
)

func validState() State {
	started := time.Date(2026, 11, 13, 9, 0, 0, 0, time.UTC)
	return State{
		Version:       1,
		ExamID:        "cks-simulation1",
		ExamNumber:    "1",
		Questions:     11,
		Mode:          ModePractice,
		Status:        StatusRunning,
		StartedAt:     started,
		DurationMS:    7200000,
		ElapsedMS:     1310000,
		LastHeartbeat: started.Add(52 * time.Minute),
		Current:       3,
		Visited:       []int{1, 2, 3},
		Flagged:       []int{2},
	}
}

func TestSaveLoadRoundTrip(t *testing.T) {
	dir := filepath.Join(t.TempDir(), ".session")
	since := time.Date(2026, 11, 13, 9, 40, 0, 0, time.UTC)
	ended := since.Add(time.Hour)
	s := validState()
	s.RunningSince = &since
	s.EndedAt = &ended
	s.EndReason = EndTimeout
	s.ResultRevealed = true
	s.Result = &scoring.Result{OK: true, Total: 5, Max: 10, Threshold: 6}

	if err := save(dir, s); err != nil {
		t.Fatal(err)
	}
	got, err := Peek(dir)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, s) {
		t.Fatalf("round trip mismatch:\n got %+v\nwant %+v", got, s)
	}

	fi, err := os.Stat(filepath.Join(dir, "session.json"))
	if err != nil {
		t.Fatal(err)
	}
	if fi.Mode().Perm() != 0o600 {
		t.Errorf("file mode = %o, want 600", fi.Mode().Perm())
	}
	di, err := os.Stat(dir)
	if err != nil {
		t.Fatal(err)
	}
	if di.Mode().Perm() != 0o700 {
		t.Errorf("dir mode = %o, want 700", di.Mode().Perm())
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		t.Errorf("want only session.json, got %v", entries)
	}
}

func TestSaveWritesEmptySlicesAsArrays(t *testing.T) {
	dir := t.TempDir()
	s := validState()
	s.Visited, s.Flagged = nil, nil
	if err := save(dir, s); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(filepath.Join(dir, "session.json"))
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"visited", "flagged"} {
		if string(m[k]) != "[]" {
			t.Errorf("%s = %s, want []", k, m[k])
		}
	}
}

func TestSaveRejectsInvalidState(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "session.json")
	bad := validState()
	bad.Current = 99

	if err := save(dir, bad); err == nil {
		t.Fatal("save of an invalid state must fail")
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("file must not exist: %v", err)
	}

	if err := save(dir, validState()); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := save(dir, bad); err == nil {
		t.Fatal("save of an invalid state must fail")
	}
	after, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(after) != string(before) {
		t.Error("invalid save changed the file")
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		t.Errorf("want only session.json, got %v", entries)
	}
}

func TestPeekNoSession(t *testing.T) {
	if _, err := Peek(t.TempDir()); !errors.Is(err, ErrNoSession) {
		t.Fatalf("err = %v, want ErrNoSession", err)
	}
	if _, err := Peek(filepath.Join(t.TempDir(), "missing")); !errors.Is(err, ErrNoSession) {
		t.Fatalf("missing dir: err = %v, want ErrNoSession", err)
	}
}

func TestPeekUnreadable(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(*State)
		raw    string
	}{
		{name: "broken json", raw: "{not json"},
		{name: "version 2", mutate: func(s *State) { s.Version = 2 }},
		{name: "current beyond questions", mutate: func(s *State) { s.Current = 99 }},
		{name: "flag beyond questions", mutate: func(s *State) { s.Flagged = []int{12} }},
		{name: "visited zero", mutate: func(s *State) { s.Visited = []int{0} }},
		{name: "current zero", mutate: func(s *State) { s.Current = 0 }},
		{name: "unknown mode", mutate: func(s *State) { s.Mode = "relaxed" }},
		{name: "unknown status", mutate: func(s *State) { s.Status = "dreaming" }},
		{name: "negative elapsed", mutate: func(s *State) { s.ElapsedMS = -1 }},
		{name: "zero duration", mutate: func(s *State) { s.DurationMS = 0 }},
		{name: "no questions", mutate: func(s *State) { s.Questions = 0; s.Current = 0 }},
		{name: "empty exam id", mutate: func(s *State) { s.ExamID = "" }},
		{name: "empty exam number", mutate: func(s *State) { s.ExamNumber = "" }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "session.json")
			raw := []byte(tc.raw)
			if tc.mutate != nil {
				s := validState()
				tc.mutate(&s)
				var err error
				if raw, err = json.Marshal(s); err != nil {
					t.Fatal(err)
				}
			}
			if err := os.WriteFile(path, raw, 0o600); err != nil {
				t.Fatal(err)
			}
			_, err := Peek(dir)
			if !errors.Is(err, ErrUnreadable) {
				t.Fatalf("err = %v, want ErrUnreadable", err)
			}
			if !strings.Contains(err.Error(), path) {
				t.Errorf("message %q lacks path %q", err, path)
			}
			after, rerr := os.ReadFile(path)
			if rerr != nil {
				t.Fatalf("file must still exist: %v", rerr)
			}
			if string(after) != string(raw) {
				t.Error("file was modified")
			}
		})
	}
}

func TestLockExclusive(t *testing.T) {
	dir := filepath.Join(t.TempDir(), ".session")
	unlock, err := Lock(dir)
	if err != nil {
		t.Fatal(err)
	}
	_, err = Lock(dir)
	if !errors.Is(err, ErrLocked) {
		t.Fatalf("err = %v, want ErrLocked", err)
	}
	if pid := strconv.Itoa(os.Getpid()); !strings.Contains(err.Error(), pid) {
		t.Errorf("message %q lacks pid %s", err, pid)
	}
	unlock()
	unlock2, err := Lock(dir)
	if err != nil {
		t.Fatalf("lock after unlock: %v", err)
	}
	unlock2()
}

// save and Lock tighten an existing session dir with a looser mode.
func TestDirModeTightened(t *testing.T) {
	for name, act := range map[string]func(dir string) error{
		"save": func(dir string) error { return save(dir, validState()) },
		"Lock": func(dir string) error {
			unlock, err := Lock(dir)
			if err == nil {
				unlock()
			}
			return err
		},
	} {
		t.Run(name, func(t *testing.T) {
			dir := filepath.Join(t.TempDir(), ".session")
			if err := os.Mkdir(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.Chmod(dir, 0o755); err != nil { //nolint:gosec // G302: the looser dir mode under test
				t.Fatal(err)
			}
			if err := act(dir); err != nil {
				t.Fatal(err)
			}
			fi, err := os.Stat(dir)
			if err != nil {
				t.Fatal(err)
			}
			if fi.Mode().Perm() != 0o700 {
				t.Errorf("dir mode = %o, want 700", fi.Mode().Perm())
			}
		})
	}
}
