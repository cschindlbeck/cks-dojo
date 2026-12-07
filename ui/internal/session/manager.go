package session

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"sync"
	"time"

	"cks-dojo/ui/internal/scoring"
)

const (
	heartbeatInterval  = 10 * time.Second
	interruptedFailure = "scoring was interrupted"
)

// Clock gives the current wall-clock time. Tests use a fake.
type Clock interface{ Now() time.Time }

// SystemClock is the real clock. Round(0) drops the monotonic reading, so
// laptop sleep counts as elapsed time.
type SystemClock struct{}

func (SystemClock) Now() time.Time { return time.Now().Round(0) }

// Scorer runs the scoring. scoring.Runner satisfies it.
type Scorer interface {
	Score(ctx context.Context) scoring.Result
}

type Options struct {
	Dir    string
	Clock  Clock                            // nil means SystemClock
	Scorer Scorer                           // required
	Logf   func(format string, args ...any) // session events for the server terminal; nil means no log
}

type NewParams struct {
	ExamID, ExamNumber string
	Mode               Mode
	Duration           time.Duration
	Questions          int
}

// Snapshot is the state as the UI sees it.
type Snapshot struct {
	Mode           Mode            `json:"mode"`
	Status         Status          `json:"status"`
	RemainingMS    int64           `json:"remaining_ms"`
	DurationMS     int64           `json:"duration_ms"`
	Current        int             `json:"current"`
	Visited        []int           `json:"visited"`
	Flagged        []int           `json:"flagged"`
	EndReason      EndReason       `json:"end_reason,omitempty"`
	ResultRevealed bool            `json:"result_revealed"`
	Result         *scoring.Result `json:"result"` // nil while hidden
}

var (
	ErrStrict      = errors.New("not available in strict mode")
	ErrBadState    = errors.New("not allowed in the current session status")
	ErrBadQuestion = errors.New("question number out of range")
)

// Manager is the session state machine. One mutex guards the state, and all
// file writes happen under it. Only the scoring run happens outside it.
type Manager struct {
	dir    string
	clock  Clock
	scorer Scorer
	logFn  func(format string, args ...any)
	ctx    context.Context // canceled by Shutdown, stops a scoring run
	cancel context.CancelFunc

	mu          sync.Mutex
	st          State
	closed      bool
	scoringDone chan struct{} // closed when the latest scoring run returned
	subs        map[int]chan Snapshot
	nextSub     int
}

func newManager(o Options) (*Manager, error) {
	if o.Dir == "" {
		return nil, errors.New("session: Options.Dir is empty")
	}
	if o.Scorer == nil {
		return nil, errors.New("session: Options.Scorer is nil")
	}
	clock := o.Clock
	if clock == nil {
		clock = SystemClock{}
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Manager{
		dir: o.Dir, clock: clock, scorer: o.Scorer, logFn: o.Logf,
		ctx: ctx, cancel: cancel, subs: map[int]chan Snapshot{},
	}, nil
}

// Create replaces any state in Dir. Status running, current 1, visited [1].
func Create(o Options, p NewParams) (*Manager, error) {
	m, err := newManager(o)
	if err != nil {
		return nil, err
	}
	now := m.clock.Now()
	st := State{
		Version:      stateVersion,
		ExamID:       p.ExamID,
		ExamNumber:   p.ExamNumber,
		Questions:    p.Questions,
		Mode:         p.Mode,
		Status:       StatusRunning,
		StartedAt:    now,
		DurationMS:   p.Duration.Milliseconds(),
		RunningSince: &now,
		Current:      1,
		Visited:      []int{1},
		Flagged:      []int{},
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if err := m.commitLocked(st); err != nil {
		m.cancel()
		return nil, err
	}
	return m, nil
}

// Open loads the state and applies the restart rules:
//   - practice and running (crash): the running span counts up to the last
//     heartbeat, then the session is paused;
//   - strict and running with the deadline in the past: End(EndTimeout);
//   - scoring (crash during scoring): ended with a failed result.
//
// A question count that differs from the session gives an error that wraps
// ErrUnreadable.
func Open(o Options, questions int) (*Manager, error) {
	m, err := newManager(o)
	if err != nil {
		return nil, err
	}
	st, err := Peek(m.dir)
	if err != nil {
		m.cancel()
		return nil, err
	}
	if st.Questions != questions {
		m.cancel()
		return nil, fmt.Errorf("%w: %s: session has %d questions, exam has %d",
			ErrUnreadable, filepath.Join(m.dir, stateFileName), st.Questions, questions)
	}
	st.Visited = sortedSet(st.Visited)
	st.Flagged = sortedSet(st.Flagged)
	switch {
	case st.Status == StatusScoring:
		st.Status = StatusEnded
		st.Result = &scoring.Result{Failure: interruptedFailure, Questions: []scoring.QuestionResult{}}
	case st.Mode == ModePractice && st.Status == StatusRunning:
		// Stopping the clock at the last heartbeat drops the time after the crash.
		stopClock(&st, st.LastHeartbeat)
		st.Status = StatusPaused
	}

	m.mu.Lock()
	defer m.mu.Unlock()
	if err := m.commitLocked(st); err != nil {
		m.cancel()
		return nil, err
	}
	hidden := st.Mode == ModeStrict && !st.ResultRevealed
	if st.Status == StatusEnded && st.Result != nil && st.Result.Failure == interruptedFailure && !hidden {
		m.logf("The last scoring run was interrupted. Use \"Retry scoring\".")
	}
	if st.Mode == ModeStrict && st.Status == StatusRunning && remaining(st, m.clock.Now()) == 0 {
		m.logf("The deadline passed while the server was down.")
		if err := m.endLocked(EndTimeout); err != nil {
			m.cancel()
			return nil, err
		}
	}
	return m, nil
}

func (m *Manager) Snapshot() Snapshot {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.snapshotLocked()
}

// SetCurrent sets the current question. While running it also marks the
// question visited. After the end it only moves (read only navigation), so
// the visited list of the end dialog stays as it was.
func (m *Manager) SetCurrent(n int) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if err := m.checkQuestionLocked(n); err != nil {
		return err
	}
	next := m.st
	switch {
	case m.closed:
		return ErrBadState
	case next.Status == StatusRunning:
		next.Visited = withNumber(next.Visited, n)
	case next.Status != StatusEnded:
		return ErrBadState
	}
	next.Current = n
	return m.commitLocked(next)
}

// SetFlag sets or clears the flag of question n. Only while running.
func (m *Manager) SetFlag(n int, on bool) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if err := m.checkQuestionLocked(n); err != nil {
		return err
	}
	if m.closed || m.st.Status != StatusRunning {
		return ErrBadState
	}
	next := m.st
	if on {
		next.Flagged = withNumber(next.Flagged, n)
	} else {
		next.Flagged = withoutNumber(next.Flagged, n)
	}
	return m.commitLocked(next)
}

func (m *Manager) Pause() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case m.closed:
		return ErrBadState
	case m.st.Mode == ModeStrict:
		return ErrStrict
	case m.st.Status != StatusRunning:
		return ErrBadState
	}
	next := m.st
	stopClock(&next, m.clock.Now())
	next.Status = StatusPaused
	if err := m.commitLocked(next); err != nil {
		return err
	}
	m.logf("Exam paused.")
	return nil
}

func (m *Manager) Resume() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case m.closed:
		return ErrBadState
	case m.st.Mode == ModeStrict:
		return ErrStrict
	case m.st.Status != StatusPaused:
		return ErrBadState
	}
	now := m.clock.Now()
	next := m.st
	next.RunningSince = &now
	next.Status = StatusRunning
	if err := m.commitLocked(next); err != nil {
		return err
	}
	m.logf("Exam resumed.")
	return nil
}

// End stops the clock and starts the scoring. A session that is already
// scoring or ended stays as it is.
func (m *Manager) End(r EndReason) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.endLocked(r)
}

// Reveal makes the result of an ended strict session visible. In practice
// mode the result is always visible, so Reveal does nothing.
func (m *Manager) Reveal() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	switch {
	case m.closed:
		return ErrBadState
	case m.st.Mode == ModePractice:
		return nil
	case m.st.Status != StatusEnded:
		return ErrBadState
	case m.st.ResultRevealed:
		return nil
	}
	next := m.st
	next.ResultRevealed = true
	if err := m.commitLocked(next); err != nil {
		return err
	}
	m.logResultLocked()
	return nil
}

// RetryScoring runs the scoring again after a failed run. In strict mode it
// works only after the reveal: its answer would tell before the reveal
// whether the scoring failed.
func (m *Manager) RetryScoring() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed || m.st.Status != StatusEnded || m.st.Result == nil || m.st.Result.OK {
		return ErrBadState
	}
	if m.st.Mode == ModeStrict && !m.st.ResultRevealed {
		return ErrBadState
	}
	next := m.st
	next.Status = StatusScoring
	next.Result = nil
	if err := m.commitLocked(next); err != nil {
		return err
	}
	m.logf("Scoring runs again.")
	m.startScoringLocked()
	return nil
}

// Tick ends a running session whose time is up and writes the heartbeat
// every 10 seconds. The server calls it every second.
func (m *Manager) Tick() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed || m.st.Status != StatusRunning {
		return
	}
	now := m.clock.Now()
	if remaining(m.st, now) == 0 {
		if err := m.endLocked(EndTimeout); err != nil {
			m.logf("Could not end the exam: %v", err)
		}
		return
	}
	if since := now.Sub(m.st.LastHeartbeat); since >= heartbeatInterval || since < 0 {
		next := m.st
		next.LastHeartbeat = now
		if err := save(m.dir, next); err != nil {
			m.logf("Could not save the session: %v", err)
			return
		}
		m.st = next
	}
}

// InputAllowed reports whether terminal input reaches the shells.
func (m *Manager) InputAllowed() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	switch m.st.Status {
	case StatusPaused, StatusScoring:
		return false
	case StatusEnded:
		return m.st.Mode != ModeStrict || m.st.ResultRevealed
	}
	return true
}

// Subscribe returns a channel that gets a snapshot after each state change.
// The channel holds one snapshot. A newer one replaces an unread one, so a
// slow subscriber never blocks. cancel closes the channel.
func (m *Manager) Subscribe() (ch <-chan Snapshot, cancel func()) {
	c := make(chan Snapshot, 1)
	m.mu.Lock()
	id := m.nextSub
	m.nextSub++
	m.subs[id] = c
	m.mu.Unlock()
	var once sync.Once
	return c, func() {
		once.Do(func() {
			m.mu.Lock()
			defer m.mu.Unlock()
			delete(m.subs, id)
			close(c)
		})
	}
}

// Wait blocks while a scoring run is in flight.
func (m *Manager) Wait() {
	for {
		m.mu.Lock()
		done := m.scoringDone
		m.mu.Unlock()
		if done == nil {
			return
		}
		select {
		case <-done:
			return
		default:
		}
		<-done // a retry can start a new run meanwhile, so look again
	}
}

// Shutdown stops a scoring run in flight and waits for it, pauses a running
// practice session and saves. A strict session keeps running. After Shutdown
// all changes give ErrBadState.
func (m *Manager) Shutdown() {
	m.mu.Lock()
	m.closed = true
	m.cancel()
	m.mu.Unlock()
	m.Wait()

	m.mu.Lock()
	defer m.mu.Unlock()
	next := m.st
	if next.Mode == ModePractice && next.Status == StatusRunning {
		stopClock(&next, m.clock.Now())
		next.Status = StatusPaused
	}
	if err := m.commitLocked(next); err != nil {
		m.logf("Could not save the session: %v", err)
	}
}

func (m *Manager) endLocked(r EndReason) error {
	if m.closed {
		return ErrBadState
	}
	if r != EndUser && r != EndTimeout {
		return fmt.Errorf("unknown end reason %q", r)
	}
	if m.st.Status == StatusScoring || m.st.Status == StatusEnded {
		return nil
	}
	now := m.clock.Now()
	next := m.st
	stopClock(&next, now)
	next.Status = StatusScoring
	next.EndReason = r
	next.EndedAt = &now
	if err := m.commitLocked(next); err != nil {
		return err
	}
	if r == EndTimeout {
		m.logf("Time is up. Exam ended. Scoring runs.")
	} else {
		m.logf("Exam ended by the candidate. Scoring runs.")
	}
	m.startScoringLocked()
	return nil
}

func (m *Manager) startScoringLocked() {
	done := make(chan struct{})
	m.scoringDone = done
	go func() {
		defer close(done)
		m.finishScoring(m.scorer.Score(m.ctx))
	}()
}

func (m *Manager) finishScoring(res scoring.Result) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !res.OK && m.ctx.Err() != nil {
		res = scoring.Result{Failure: interruptedFailure, Log: res.Log, Questions: []scoring.QuestionResult{}}
	}
	next := m.st
	next.Status = StatusEnded
	next.Result = &res
	if err := m.commitLocked(next); err != nil {
		// Keep the result in memory, so the UI shows it even without the file.
		m.logf("Could not save the scoring result: %v", err)
		m.st = next
		m.broadcastLocked()
	}
	m.logResultLocked()
}

func (m *Manager) logResultLocked() {
	r := m.st.Result
	switch {
	case r == nil:
	case m.st.Mode == ModeStrict && !m.st.ResultRevealed:
		m.logf("Scoring done. The result stays hidden until \"Show result\".")
	case !r.OK:
		m.logf("Scoring failed: %s", r.Failure)
	default:
		verdict := "FAIL"
		if r.Passed {
			verdict = "PASS"
		}
		m.logf("Scoring done. TOTAL: %d / %d -- %s (threshold: %d)", r.Total, r.Max, verdict, r.Threshold)
	}
}

// commitLocked saves next and then makes it the current state and tells the
// subscribers. If the save fails, nothing changes.
func (m *Manager) commitLocked(next State) error {
	next.LastHeartbeat = m.clock.Now()
	if err := save(m.dir, next); err != nil {
		return err
	}
	m.st = next
	m.broadcastLocked()
	return nil
}

func (m *Manager) broadcastLocked() {
	if len(m.subs) == 0 {
		return
	}
	snap := m.snapshotLocked()
	for _, c := range m.subs {
		select {
		case <-c:
		default:
		}
		// Only this method sends, and it holds the lock, so the buffer is
		// free now and the send does not block.
		c <- snap
	}
}

func (m *Manager) snapshotLocked() Snapshot {
	st := m.st
	s := Snapshot{
		Mode:           st.Mode,
		Status:         st.Status,
		RemainingMS:    remaining(st, m.clock.Now()).Milliseconds(),
		DurationMS:     st.DurationMS,
		Current:        st.Current,
		Visited:        append([]int{}, st.Visited...),
		Flagged:        append([]int{}, st.Flagged...),
		EndReason:      st.EndReason,
		ResultRevealed: st.ResultRevealed,
	}
	if st.Mode == ModePractice || st.ResultRevealed {
		s.Result = st.Result
	}
	return s
}

func (m *Manager) checkQuestionLocked(n int) error {
	if n < 1 || n > m.st.Questions {
		return fmt.Errorf("%w: %d, want 1..%d", ErrBadQuestion, n, m.st.Questions)
	}
	return nil
}

func (m *Manager) logf(format string, args ...any) {
	if m.logFn != nil {
		m.logFn(format, args...)
	}
}

// remaining is the time left, never below 0. Practice counts running time
// only. Strict counts wall-clock time from the start up to the end.
func remaining(st State, now time.Time) time.Duration {
	duration := time.Duration(st.DurationMS) * time.Millisecond
	var left time.Duration
	if st.Mode == ModeStrict {
		end := now
		if st.EndedAt != nil {
			end = *st.EndedAt
		}
		left = st.StartedAt.Add(duration).Sub(end)
	} else {
		left = duration - time.Duration(st.ElapsedMS)*time.Millisecond
		if st.RunningSince != nil {
			left -= max(0, now.Sub(*st.RunningSince))
		}
	}
	return max(0, left)
}

// stopClock adds the running span up to `at` to the elapsed time of a
// practice session and clears running_since. A clock that went backwards
// adds nothing.
func stopClock(st *State, at time.Time) {
	if st.RunningSince == nil {
		return
	}
	if st.Mode == ModePractice {
		st.ElapsedMS += max(0, at.Sub(*st.RunningSince)).Milliseconds()
	}
	st.RunningSince = nil
}

// withNumber returns a sorted copy of list that holds n. The input stays as
// it is, because older states share the backing array.
func withNumber(list []int, n int) []int {
	i, found := slices.BinarySearch(list, n)
	if found {
		return list
	}
	return slices.Insert(slices.Clone(list), i, n)
}

func withoutNumber(list []int, n int) []int {
	i, found := slices.BinarySearch(list, n)
	if !found {
		return list
	}
	return slices.Delete(slices.Clone(list), i, i+1)
}

func sortedSet(list []int) []int {
	out := slices.Clone(list)
	slices.Sort(out)
	return slices.Compact(out)
}
