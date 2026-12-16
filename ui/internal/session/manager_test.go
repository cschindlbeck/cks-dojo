package session

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"cks-dojo/ui/internal/scoring"
)

var t0 = time.Date(2026, 11, 13, 9, 0, 0, 0, time.UTC)

type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func newFakeClock() *fakeClock { return &fakeClock{now: t0} }

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *fakeClock) Advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// fakeScorer records calls and returns a set result. With a block channel it
// waits for a receive or a close, or for the context to end.
type fakeScorer struct {
	mu     sync.Mutex
	calls  int
	result scoring.Result
	block  chan struct{}
}

func (f *fakeScorer) Score(ctx context.Context) scoring.Result {
	f.mu.Lock()
	f.calls++
	res, block := f.result, f.block
	f.mu.Unlock()
	if block != nil {
		select {
		case <-block:
		case <-ctx.Done():
			return scoring.Result{Failure: "scoring script failed", Log: "killed", Questions: []scoring.QuestionResult{}}
		}
	}
	return res
}

func (f *fakeScorer) Calls() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.calls
}

func (f *fakeScorer) Set(r scoring.Result) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.result = r
}

func okResult() scoring.Result {
	return scoring.Result{
		OK: true, Total: 50, Max: 100, Threshold: 67, Passed: false,
		Questions: []scoring.QuestionResult{{
			Number: 1, Title: "RBAC", Score: 5, Max: 8,
			Criteria: []scoring.Criterion{{Passed: true, Text: "role exists"}},
		}},
	}
}

func failedResult() scoring.Result {
	return scoring.Result{Failure: "cluster not reachable", Log: "probe failed", Questions: []scoring.QuestionResult{}}
}

type env struct {
	dir    string
	clock  *fakeClock
	scorer *fakeScorer
	logs   *logRecorder
}

type logRecorder struct {
	mu    sync.Mutex
	lines []string
}

func (l *logRecorder) Logf(format string, args ...any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.lines = append(l.lines, fmt.Sprintf(format, args...))
}

func (l *logRecorder) Text() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return strings.Join(l.lines, "\n")
}

func newEnv(t *testing.T) *env {
	t.Helper()
	return &env{
		dir:    filepath.Join(t.TempDir(), ".session"),
		clock:  newFakeClock(),
		scorer: &fakeScorer{result: okResult()},
		logs:   &logRecorder{},
	}
}

func (e *env) options() Options {
	return Options{Dir: e.dir, Clock: e.clock, Scorer: e.scorer, Logf: e.logs.Logf}
}

func (e *env) create(t *testing.T, mode Mode) *Manager {
	t.Helper()
	m, err := Create(e.options(), NewParams{
		ExamID: "cks-simulation1", ExamNumber: "1", Mode: mode,
		Duration: 120 * time.Minute, Questions: 11,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(m.Shutdown)
	return m
}

func (e *env) open(t *testing.T) *Manager {
	t.Helper()
	m, err := Open(e.options(), 11)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(m.Shutdown)
	return m
}

func (e *env) disk(t *testing.T) State {
	t.Helper()
	s, err := Peek(e.dir)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func wantInts(t *testing.T, name string, got, want []int) {
	t.Helper()
	if got == nil || !reflect.DeepEqual(got, want) {
		t.Errorf("%s = %#v, want %v", name, got, want)
	}
}

func wantRemaining(t *testing.T, m *Manager, want time.Duration) {
	t.Helper()
	if got := m.Snapshot().RemainingMS; got != want.Milliseconds() {
		t.Errorf("remaining = %v, want %v", time.Duration(got)*time.Millisecond, want)
	}
}

// receive returns the snapshot in ch or fails after one second.
func receive(t *testing.T, ch <-chan Snapshot) Snapshot {
	t.Helper()
	select {
	case s := <-ch:
		return s
	case <-time.After(time.Second):
		t.Fatal("no snapshot received")
		return Snapshot{}
	}
}

func TestCreateInitialState(t *testing.T) {
	e := newEnv(t)
	old := validState()
	old.Status = StatusEnded
	old.Current = 7
	if err := save(e.dir, old); err != nil {
		t.Fatal(err)
	}

	m := e.create(t, ModePractice)
	s := m.Snapshot()
	if s.Mode != ModePractice || s.Status != StatusRunning || s.Current != 1 {
		t.Errorf("snapshot = %+v", s)
	}
	wantInts(t, "visited", s.Visited, []int{1})
	wantInts(t, "flagged", s.Flagged, []int{})
	if s.DurationMS != (120 * time.Minute).Milliseconds() {
		t.Errorf("duration_ms = %d", s.DurationMS)
	}
	wantRemaining(t, m, 120*time.Minute)
	if s.Result != nil || s.ResultRevealed || s.EndReason != "" {
		t.Errorf("fresh session has end data: %+v", s)
	}
	if !m.InputAllowed() {
		t.Error("input must be allowed in a running session")
	}

	d := e.disk(t)
	if d.Status != StatusRunning || d.Current != 1 || d.Questions != 11 || d.ExamID != "cks-simulation1" || d.ExamNumber != "1" {
		t.Errorf("disk = %+v", d)
	}
	if !d.StartedAt.Equal(t0) || !d.LastHeartbeat.Equal(t0) || d.RunningSince == nil || !d.RunningSince.Equal(t0) {
		t.Errorf("times on disk: started %v heartbeat %v running_since %v", d.StartedAt, d.LastHeartbeat, d.RunningSince)
	}
	if d.ElapsedMS != 0 || d.EndedAt != nil || d.Result != nil {
		t.Errorf("old session data survived: %+v", d)
	}
}

func TestCreateNeedsScorer(t *testing.T) {
	e := newEnv(t)
	o := e.options()
	o.Scorer = nil
	if _, err := Create(o, NewParams{ExamID: "x", ExamNumber: "1", Mode: ModePractice, Duration: time.Hour, Questions: 3}); err == nil {
		t.Fatal("Create without scorer must fail")
	}
}

func TestNavigationAndFlags(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)

	for _, n := range []int{3, 3, 2} {
		if err := m.SetCurrent(n); err != nil {
			t.Fatal(err)
		}
	}
	if err := m.SetCurrent(3); err != nil {
		t.Fatal(err)
	}
	s := m.Snapshot()
	if s.Current != 3 {
		t.Errorf("current = %d, want 3", s.Current)
	}
	wantInts(t, "visited", s.Visited, []int{1, 2, 3})

	if err := m.SetFlag(2, true); err != nil {
		t.Fatal(err)
	}
	wantInts(t, "flagged", m.Snapshot().Flagged, []int{2})
	if err := m.SetFlag(2, false); err != nil {
		t.Fatal(err)
	}
	wantInts(t, "flagged", m.Snapshot().Flagged, []int{})
	for _, n := range []int{9, 5, 9} {
		if err := m.SetFlag(n, true); err != nil {
			t.Fatal(err)
		}
	}
	wantInts(t, "flagged", m.Snapshot().Flagged, []int{5, 9})

	for _, n := range []int{0, 12} {
		if err := m.SetCurrent(n); !errors.Is(err, ErrBadQuestion) {
			t.Errorf("SetCurrent(%d) = %v, want ErrBadQuestion", n, err)
		}
		if err := m.SetFlag(n, true); !errors.Is(err, ErrBadQuestion) {
			t.Errorf("SetFlag(%d) = %v, want ErrBadQuestion", n, err)
		}
	}

	m.Shutdown()
	r := e.open(t)
	s = r.Snapshot()
	if s.Current != 3 {
		t.Errorf("reopened current = %d, want 3", s.Current)
	}
	wantInts(t, "reopened visited", s.Visited, []int{1, 2, 3})
	wantInts(t, "reopened flagged", s.Flagged, []int{5, 9})
}

func TestNavigationWhilePausedAndAfterEnd(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	if err := m.Pause(); err != nil {
		t.Fatal(err)
	}
	if err := m.SetCurrent(2); !errors.Is(err, ErrBadState) {
		t.Errorf("SetCurrent while paused = %v, want ErrBadState", err)
	}
	if err := m.SetFlag(2, true); !errors.Is(err, ErrBadState) {
		t.Errorf("SetFlag while paused = %v, want ErrBadState", err)
	}
	if err := m.Resume(); err != nil {
		t.Fatal(err)
	}
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()

	if err := m.SetCurrent(5); err != nil {
		t.Fatalf("SetCurrent after the end: %v", err)
	}
	s := m.Snapshot()
	if s.Current != 5 {
		t.Errorf("current = %d, want 5", s.Current)
	}
	wantInts(t, "visited after end", s.Visited, []int{1})
	if err := m.SetFlag(5, true); !errors.Is(err, ErrBadState) {
		t.Errorf("SetFlag after the end = %v, want ErrBadState", err)
	}
}

func TestRemainingPractice(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)

	e.clock.Advance(10 * time.Minute)
	wantRemaining(t, m, 110*time.Minute)
	if err := m.Resume(); !errors.Is(err, ErrBadState) {
		t.Errorf("Resume while running = %v, want ErrBadState", err)
	}
	if err := m.Pause(); err != nil {
		t.Fatal(err)
	}
	if err := m.Pause(); !errors.Is(err, ErrBadState) {
		t.Errorf("Pause while paused = %v, want ErrBadState", err)
	}
	if m.InputAllowed() {
		t.Error("input must be blocked while paused")
	}
	e.clock.Advance(30 * time.Minute)
	wantRemaining(t, m, 110*time.Minute)
	if d := e.disk(t); d.Status != StatusPaused || d.RunningSince != nil || d.ElapsedMS != (10*time.Minute).Milliseconds() {
		t.Errorf("paused disk state: status %s running_since %v elapsed %d", d.Status, d.RunningSince, d.ElapsedMS)
	}
	if err := m.Resume(); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(5 * time.Minute)
	wantRemaining(t, m, 105*time.Minute)
}

func TestRemainingStrict(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModeStrict)
	e.clock.Advance(25 * time.Minute)
	wantRemaining(t, m, 95*time.Minute)
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()
	e.clock.Advance(10 * time.Minute)
	wantRemaining(t, m, 95*time.Minute)
}

func TestPauseRefusedInStrict(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModeStrict)
	if err := m.Pause(); !errors.Is(err, ErrStrict) {
		t.Errorf("Pause = %v, want ErrStrict", err)
	}
	if err := m.Resume(); !errors.Is(err, ErrStrict) {
		t.Errorf("Resume = %v, want ErrStrict", err)
	}
	if s := m.Snapshot(); s.Status != StatusRunning {
		t.Errorf("status = %s, want running", s.Status)
	}
}

func TestTimeoutEndsOnce(t *testing.T) {
	for _, mode := range []Mode{ModePractice, ModeStrict} {
		t.Run(string(mode), func(t *testing.T) {
			e := newEnv(t)
			m := e.create(t, mode)
			e.clock.Advance(119 * time.Minute)
			m.Tick()
			if s := m.Snapshot(); s.Status != StatusRunning {
				t.Fatalf("status before the deadline = %s", s.Status)
			}
			e.clock.Advance(2 * time.Minute)
			m.Tick()
			m.Tick()
			m.Tick()
			m.Wait()
			if c := e.scorer.Calls(); c != 1 {
				t.Errorf("scorer calls = %d, want 1", c)
			}
			s := m.Snapshot()
			if s.Status != StatusEnded || s.EndReason != EndTimeout || s.RemainingMS != 0 {
				t.Errorf("snapshot = status %s reason %q remaining %d", s.Status, s.EndReason, s.RemainingMS)
			}
			if d := e.disk(t); d.Status != StatusEnded || d.EndReason != EndTimeout || d.EndedAt == nil {
				t.Errorf("disk = status %s reason %q ended_at %v", d.Status, d.EndReason, d.EndedAt)
			}
		})
	}
}

func TestPausedDoesNotExpire(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	if err := m.Pause(); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(3 * time.Hour)
	m.Tick()
	m.Wait()
	if s := m.Snapshot(); s.Status != StatusPaused {
		t.Errorf("status = %s, want paused", s.Status)
	}
	if c := e.scorer.Calls(); c != 0 {
		t.Errorf("scorer calls = %d, want 0", c)
	}
}

func TestEndFlow(t *testing.T) {
	e := newEnv(t)
	e.scorer.block = make(chan struct{})
	m := e.create(t, ModePractice)
	e.clock.Advance(20 * time.Minute)

	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	s := m.Snapshot()
	if s.Status != StatusScoring || s.Result != nil {
		t.Errorf("during scoring: status %s result %v", s.Status, s.Result)
	}
	if m.InputAllowed() {
		t.Error("input must be blocked while scoring")
	}
	if d := e.disk(t); d.Status != StatusScoring || d.EndReason != EndUser || d.EndedAt == nil || !d.EndedAt.Equal(t0.Add(20*time.Minute)) {
		t.Errorf("disk during scoring = status %s reason %q ended_at %v", d.Status, d.EndReason, d.EndedAt)
	}

	close(e.scorer.block)
	m.Wait()
	s = m.Snapshot()
	want := okResult()
	if s.Status != StatusEnded || s.EndReason != EndUser {
		t.Errorf("after scoring: status %s reason %q", s.Status, s.EndReason)
	}
	if s.Result == nil || !reflect.DeepEqual(*s.Result, want) {
		t.Errorf("result = %+v, want %+v", s.Result, want)
	}
	if d := e.disk(t); d.Result == nil || !reflect.DeepEqual(*d.Result, want) {
		t.Errorf("disk result = %+v", d.Result)
	}
	if !m.InputAllowed() {
		t.Error("input must be allowed after the end in practice")
	}
	wantRemaining(t, m, 100*time.Minute)

	if err := m.End(EndUser); err != nil {
		t.Errorf("second End = %v", err)
	}
	m.Wait()
	if c := e.scorer.Calls(); c != 1 {
		t.Errorf("scorer calls = %d, want 1", c)
	}
	if !strings.Contains(e.logs.Text(), "TOTAL: 50 / 100 -- FAIL (threshold: 67)") {
		t.Errorf("log lacks the total line:\n%s", e.logs.Text())
	}
}

func TestScoringFailedAndRetry(t *testing.T) {
	e := newEnv(t)
	e.scorer.Set(failedResult())
	m := e.create(t, ModePractice)
	if err := m.RetryScoring(); !errors.Is(err, ErrBadState) {
		t.Errorf("RetryScoring while running = %v, want ErrBadState", err)
	}
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()
	s := m.Snapshot()
	if s.Status != StatusEnded || s.Result == nil || s.Result.OK || s.Result.Failure != "cluster not reachable" {
		t.Fatalf("after failed scoring: %+v result %+v", s, s.Result)
	}
	if !strings.Contains(e.logs.Text(), "cluster not reachable") {
		t.Errorf("log lacks the failure:\n%s", e.logs.Text())
	}

	e.scorer.Set(okResult())
	if err := m.RetryScoring(); err != nil {
		t.Fatal(err)
	}
	m.Wait()
	if c := e.scorer.Calls(); c != 2 {
		t.Errorf("scorer calls = %d, want 2", c)
	}
	s = m.Snapshot()
	if s.Status != StatusEnded || s.Result == nil || !s.Result.OK {
		t.Fatalf("after retry: status %s result %+v", s.Status, s.Result)
	}
	if err := m.RetryScoring(); !errors.Is(err, ErrBadState) {
		t.Errorf("RetryScoring after success = %v, want ErrBadState", err)
	}
}

// The answer of RetryScoring must not tell a strict client before the
// reveal whether the scoring failed.
func TestRetryRefusedBeforeRevealInStrict(t *testing.T) {
	e := newEnv(t)
	e.scorer.Set(failedResult())
	m := e.create(t, ModeStrict)
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()

	if err := m.RetryScoring(); !errors.Is(err, ErrBadState) {
		t.Errorf("RetryScoring before the reveal = %v, want ErrBadState", err)
	}
	m.Wait()
	if c := e.scorer.Calls(); c != 1 {
		t.Errorf("scorer calls = %d, want 1", c)
	}
	if d := e.disk(t); d.Status != StatusEnded || d.Result == nil || d.Result.OK || d.ResultRevealed {
		t.Errorf("disk after refused retry: status %s result %+v revealed %v", d.Status, d.Result, d.ResultRevealed)
	}

	if err := m.Reveal(); err != nil {
		t.Fatal(err)
	}
	e.scorer.Set(okResult())
	if err := m.RetryScoring(); err != nil {
		t.Fatalf("RetryScoring after the reveal = %v", err)
	}
	m.Wait()
	if s := m.Snapshot(); s.Status != StatusEnded || s.Result == nil || !s.Result.OK {
		t.Errorf("after retry: status %s result %+v", s.Status, s.Result)
	}
}

func TestStrictHidesResult(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModeStrict)
	ch, cancel := m.Subscribe()
	defer cancel()
	if err := m.Reveal(); !errors.Is(err, ErrBadState) {
		t.Errorf("Reveal while running = %v, want ErrBadState", err)
	}

	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()
	s := m.Snapshot()
	if s.Status != StatusEnded || s.Result != nil || s.ResultRevealed {
		t.Errorf("hidden phase snapshot = status %s result %v revealed %v", s.Status, s.Result, s.ResultRevealed)
	}
	if sub := receive(t, ch); sub.Status != StatusEnded || sub.Result != nil {
		t.Errorf("subscriber snapshot = status %s result %v", sub.Status, sub.Result)
	}
	if m.InputAllowed() {
		t.Error("input must be blocked in strict mode before the reveal")
	}
	if d := e.disk(t); d.Result == nil || !d.Result.OK || d.ResultRevealed {
		t.Errorf("disk in hidden phase: result %v revealed %v", d.Result, d.ResultRevealed)
	}
	if strings.Contains(e.logs.Text(), "TOTAL") {
		t.Errorf("log shows the total before the reveal:\n%s", e.logs.Text())
	}

	if err := m.Reveal(); err != nil {
		t.Fatal(err)
	}
	s = m.Snapshot()
	if s.Result == nil || !s.Result.OK || !s.ResultRevealed {
		t.Errorf("revealed snapshot = result %v revealed %v", s.Result, s.ResultRevealed)
	}
	if sub := receive(t, ch); sub.Result == nil {
		t.Error("subscriber snapshot after reveal has no result")
	}
	if !m.InputAllowed() {
		t.Error("input must be allowed after the reveal")
	}
	if d := e.disk(t); d.Result == nil || !d.Result.OK || !d.ResultRevealed {
		t.Errorf("disk after reveal: result %v revealed %v", d.Result, d.ResultRevealed)
	}
	if !strings.Contains(e.logs.Text(), "TOTAL: 50 / 100") {
		t.Errorf("log lacks the total after the reveal:\n%s", e.logs.Text())
	}
}

func TestStrictHidesFailureInLog(t *testing.T) {
	e := newEnv(t)
	e.scorer.Set(failedResult())
	m := e.create(t, ModeStrict)
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Wait()
	if strings.Contains(e.logs.Text(), "cluster not reachable") {
		t.Errorf("log shows the failure before the reveal:\n%s", e.logs.Text())
	}
	if err := m.Reveal(); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(e.logs.Text(), "Scoring failed: cluster not reachable") {
		t.Errorf("log lacks the failure after the reveal:\n%s", e.logs.Text())
	}
}

func TestRevealInPracticeIsNoop(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	if err := m.Reveal(); err != nil {
		t.Errorf("Reveal in practice = %v", err)
	}
	if d := e.disk(t); d.ResultRevealed {
		t.Error("Reveal in practice changed the file")
	}
}

func TestShutdownPausesPractice(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	e.clock.Advance(5 * time.Minute)
	m.Shutdown()
	d := e.disk(t)
	if d.Status != StatusPaused || d.RunningSince != nil || d.ElapsedMS != (5*time.Minute).Milliseconds() {
		t.Errorf("practice after shutdown: status %s running_since %v elapsed %d", d.Status, d.RunningSince, d.ElapsedMS)
	}

	e2 := newEnv(t)
	s := e2.create(t, ModeStrict)
	e2.clock.Advance(5 * time.Minute)
	s.Shutdown()
	if d := e2.disk(t); d.Status != StatusRunning {
		t.Errorf("strict after shutdown: status %s, want running", d.Status)
	}
}

func TestShutdownInterruptsScoring(t *testing.T) {
	e := newEnv(t)
	e.scorer.block = make(chan struct{})
	m := e.create(t, ModePractice)
	if err := m.End(EndUser); err != nil {
		t.Fatal(err)
	}
	m.Shutdown()
	d := e.disk(t)
	if d.Status != StatusEnded || d.Result == nil || d.Result.OK || d.Result.Failure != "scoring was interrupted" {
		t.Errorf("after shutdown during scoring: status %s result %+v", d.Status, d.Result)
	}
	if err := m.End(EndUser); err != nil && !errors.Is(err, ErrBadState) {
		t.Errorf("End after shutdown = %v", err)
	}
	if err := m.RetryScoring(); !errors.Is(err, ErrBadState) {
		t.Errorf("RetryScoring after shutdown = %v, want ErrBadState", err)
	}
	if c := e.scorer.Calls(); c != 1 {
		t.Errorf("scorer calls = %d, want 1", c)
	}
}

func TestOpenAfterCrashPractice(t *testing.T) {
	e := newEnv(t)
	st := validState()
	since := t0
	st.RunningSince = &since
	st.LastHeartbeat = t0.Add(7 * time.Minute)
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(2 * time.Hour)

	m := e.open(t)
	want := st.ElapsedMS + (7 * time.Minute).Milliseconds()
	s := m.Snapshot()
	if s.Status != StatusPaused {
		t.Errorf("status = %s, want paused", s.Status)
	}
	wantRemaining(t, m, 120*time.Minute-time.Duration(want)*time.Millisecond)
	d := e.disk(t)
	if d.Status != StatusPaused || d.RunningSince != nil || d.ElapsedMS != want {
		t.Errorf("disk = status %s running_since %v elapsed %d, want elapsed %d", d.Status, d.RunningSince, d.ElapsedMS, want)
	}
	if c := e.scorer.Calls(); c != 0 {
		t.Errorf("scorer calls = %d, want 0", c)
	}
}

func TestOpenAfterCleanStopPractice(t *testing.T) {
	e := newEnv(t)
	st := validState()
	st.Status = StatusPaused
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(5 * time.Hour)
	m := e.open(t)
	if s := m.Snapshot(); s.Status != StatusPaused {
		t.Errorf("status = %s, want paused", s.Status)
	}
	if d := e.disk(t); d.ElapsedMS != st.ElapsedMS {
		t.Errorf("elapsed = %d, want %d", d.ElapsedMS, st.ElapsedMS)
	}
}

func TestOpenStrictBeforeDeadline(t *testing.T) {
	e := newEnv(t)
	st := validState()
	st.Mode = ModeStrict
	st.StartedAt = t0
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(90 * time.Minute)
	m := e.open(t)
	if s := m.Snapshot(); s.Status != StatusRunning {
		t.Errorf("status = %s, want running", s.Status)
	}
	wantRemaining(t, m, 30*time.Minute)
}

func TestOpenStrictAfterDeadline(t *testing.T) {
	e := newEnv(t)
	st := validState()
	st.Mode = ModeStrict
	st.StartedAt = t0
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	e.clock.Advance(3 * time.Hour)
	m := e.open(t)
	m.Wait()
	s := m.Snapshot()
	if s.Status != StatusEnded || s.EndReason != EndTimeout || s.RemainingMS != 0 {
		t.Errorf("snapshot = status %s reason %q remaining %d", s.Status, s.EndReason, s.RemainingMS)
	}
	if c := e.scorer.Calls(); c != 1 {
		t.Errorf("scorer calls = %d, want 1", c)
	}
	if d := e.disk(t); d.Status != StatusEnded || d.Result == nil {
		t.Errorf("disk = status %s result %v", d.Status, d.Result)
	}
}

func TestOpenInterruptedScoring(t *testing.T) {
	e := newEnv(t)
	st := validState()
	ended := t0.Add(time.Hour)
	st.Status = StatusScoring
	st.EndedAt = &ended
	st.EndReason = EndUser
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	m := e.open(t)
	s := m.Snapshot()
	if s.Status != StatusEnded || s.Result == nil || s.Result.OK || s.Result.Failure != "scoring was interrupted" {
		t.Errorf("snapshot = status %s result %+v", s.Status, s.Result)
	}
	if d := e.disk(t); d.Status != StatusEnded || d.Result == nil || d.Result.Failure != "scoring was interrupted" {
		t.Errorf("disk = status %s result %+v", d.Status, d.Result)
	}
	if c := e.scorer.Calls(); c != 0 {
		t.Errorf("scorer calls = %d, want 0", c)
	}
}

func TestOpenInterruptedScoringStrictLogsOnlyAfterReveal(t *testing.T) {
	e := newEnv(t)
	st := validState()
	ended := t0.Add(time.Hour)
	st.Mode = ModeStrict
	st.Status = StatusScoring
	st.EndedAt = &ended
	st.EndReason = EndUser
	if err := save(e.dir, st); err != nil {
		t.Fatal(err)
	}
	m := e.open(t)
	if strings.Contains(e.logs.Text(), "interrupted") {
		t.Errorf("log shows the interruption before the reveal:\n%s", e.logs.Text())
	}
	if err := m.Reveal(); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(e.logs.Text(), "Scoring failed: scoring was interrupted") {
		t.Errorf("log lacks the interruption after the reveal:\n%s", e.logs.Text())
	}
}

func TestOpenQuestionCountChanged(t *testing.T) {
	e := newEnv(t)
	if err := save(e.dir, validState()); err != nil {
		t.Fatal(err)
	}
	if _, err := Open(e.options(), 12); !errors.Is(err, ErrUnreadable) {
		t.Fatalf("err = %v, want ErrUnreadable", err)
	}
}

func TestOpenNoSession(t *testing.T) {
	e := newEnv(t)
	if _, err := Open(e.options(), 11); !errors.Is(err, ErrNoSession) {
		t.Fatalf("err = %v, want ErrNoSession", err)
	}
}

func TestHeartbeat(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	path := filepath.Join(e.dir, "session.json")
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}

	e.clock.Advance(3 * time.Second)
	m.Tick()
	after, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(after) != string(before) {
		t.Error("Tick after 3 s wrote the file")
	}

	e.clock.Advance(7 * time.Second)
	m.Tick()
	if d := e.disk(t); !d.LastHeartbeat.Equal(t0.Add(10 * time.Second)) {
		t.Errorf("last_heartbeat = %v, want %v", d.LastHeartbeat, t0.Add(10*time.Second))
	}
}

func TestTwoSubscribers(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	a, cancelA := m.Subscribe()
	b, cancelB := m.Subscribe()
	idle, cancelIdle := m.Subscribe()
	defer cancelB()
	defer cancelIdle()

	if err := m.SetFlag(4, true); err != nil {
		t.Fatal(err)
	}
	for name, ch := range map[string]<-chan Snapshot{"a": a, "b": b} {
		wantInts(t, name+" flagged", receive(t, ch).Flagged, []int{4})
	}

	done := make(chan error, 1)
	go func() {
		for _, n := range []int{5, 6, 7} {
			if err := m.SetFlag(n, true); err != nil {
				done <- err
				return
			}
		}
		done <- m.SetFlag(7, false)
	}()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("SetFlag blocked on a subscriber that never reads")
	}
	wantInts(t, "idle subscriber latest flagged", receive(t, idle).Flagged, []int{4, 5, 6})

	cancelA()
	cancelA()
	closed := make(chan struct{})
	go func() {
		for range a {
		}
		close(closed)
	}()
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Error("channel a must be closed after cancel")
	}
	if err := m.SetFlag(8, true); err != nil {
		t.Fatal(err)
	}
}

func TestConcurrentUse(t *testing.T) {
	e := newEnv(t)
	m := e.create(t, ModePractice)
	ch, cancel := m.Subscribe()
	defer cancel()

	var wg sync.WaitGroup
	stop := make(chan struct{})
	worker := make(chan struct{})
	wg.Add(2)
	go func() {
		defer wg.Done()
		for {
			select {
			case <-stop:
				return
			default:
				e.clock.Advance(time.Second)
				m.Tick()
			}
		}
	}()
	go func() {
		defer wg.Done()
		for {
			select {
			case <-stop:
				return
			case <-ch:
			}
		}
	}()
	go func() {
		defer close(worker)
		for i := range 50 {
			n := i%11 + 1
			_ = m.SetCurrent(n)
			_ = m.SetFlag(n, i%2 == 0)
			_ = m.Pause()
			_ = m.Resume()
			_ = m.Snapshot()
			_ = m.InputAllowed()
		}
		_ = m.End(EndUser)
		m.Wait()
	}()
	<-worker
	close(stop)
	wg.Wait()
	m.Wait()
}
