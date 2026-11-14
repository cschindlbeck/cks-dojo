package server

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"testing/fstest"
	"time"

	"cks-dojo/ui/internal/exam"
	"cks-dojo/ui/internal/scoring"
	"cks-dojo/ui/internal/session"
	"cks-dojo/ui/internal/term"
	"cks-dojo/ui/web"
)

const waitLimit = 5 * time.Second

type fakeClock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *fakeClock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

// fakeScorer returns the result that was set last.
type fakeScorer struct {
	mu     sync.Mutex
	result scoring.Result
}

func (f *fakeScorer) Score(context.Context) scoring.Result {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.result
}

func (f *fakeScorer) set(r scoring.Result) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.result = r
}

func okResult() scoring.Result {
	return scoring.Result{
		OK: true, Total: 7, Max: 10, Threshold: 6, Passed: true,
		Questions: []scoring.QuestionResult{},
	}
}

func failedResult() scoring.Result {
	return scoring.Result{Failure: "cluster not reachable", Log: "probe failed", Questions: []scoring.QuestionResult{}}
}

var (
	realExamOnce sync.Once
	realExam     *exam.Exam
	realExamErr  error
)

func loadExam(t *testing.T) *exam.Exam {
	t.Helper()
	realExamOnce.Do(func() {
		realExam, realExamErr = exam.Load(context.Background(), "../../..", "1")
	})
	if realExamErr != nil {
		t.Fatal(realExamErr)
	}
	return realExam
}

type envOpts struct {
	mode   session.Mode
	static fs.FS
	logf   func(format string, args ...any)
}

type testEnv struct {
	base   string // http://127.0.0.1:<port>
	client *http.Client
	sess   *session.Manager
	terms  *term.Manager
	scorer *fakeScorer
}

// newEnv starts the full handler on a loopback port with a real session
// manager, a real terminal manager running /bin/sh, and performs the token
// exchange, so the client holds the cookie.
func newEnv(t *testing.T, o envOpts) *testEnv {
	t.Helper()
	if o.mode == "" {
		o.mode = session.ModePractice
	}
	if o.static == nil {
		o.static = web.FS
	}
	ex := loadExam(t)
	scorer := &fakeScorer{result: okResult()}
	sess, err := session.Create(session.Options{
		Dir:    t.TempDir(),
		Clock:  &fakeClock{now: time.Date(2026, 11, 13, 9, 0, 0, 0, time.UTC)},
		Scorer: scorer,
	}, session.NewParams{
		ExamID: ex.Config.ID, ExamNumber: ex.Number, Mode: o.mode,
		Duration: time.Hour, Questions: len(ex.Questions),
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(sess.Shutdown)

	home := t.TempDir()
	terms := term.NewManager(term.ShellSpec{
		Path: "/bin/sh",
		Dir:  home,
		Env: []string{
			"PATH=/usr/bin:/bin",
			"HOME=" + home,
			"HISTFILE=/dev/null",
			"INPUTRC=/dev/null",
			"TERM=xterm-256color",
			"PS1=$ ",
		},
	}, sess.InputAllowed)
	t.Cleanup(terms.Shutdown)

	ts := httptest.NewUnstartedServer(nil)
	port := ts.Listener.Addr().(*net.TCPAddr).Port
	token, err := NewToken()
	if err != nil {
		t.Fatal(err)
	}
	ts.Config.Handler = New(Deps{
		Exam: ex, Session: sess, Terms: terms,
		Token: token, Port: port, Static: o.static, Logf: o.logf,
	})
	ts.Start()
	t.Cleanup(ts.Close)

	jar, err := cookiejar.New(nil)
	if err != nil {
		t.Fatal(err)
	}
	e := &testEnv{
		base:   "http://127.0.0.1:" + strconv.Itoa(port),
		client: &http.Client{Jar: jar},
		sess:   sess,
		terms:  terms,
		scorer: scorer,
	}
	resp, err := e.client.Get(e.base + "/?token=" + token)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK || len(jar.Cookies(resp.Request.URL)) != 1 {
		t.Fatalf("token exchange: code %d, cookies %v", resp.StatusCode, jar.Cookies(resp.Request.URL))
	}
	return e
}

func (e *testEnv) origin() string { return e.base }

// do sends a request with the Origin header. A non-empty body is sent as JSON.
func (e *testEnv) do(t *testing.T, method, path, body string) (int, []byte) {
	t.Helper()
	req, err := http.NewRequest(method, e.base+path, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Origin", e.origin())
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	return resp.StatusCode, raw
}

// mustDo is do with an expected status code.
func (e *testEnv) mustDo(t *testing.T, want int, method, path, body string) []byte {
	t.Helper()
	code, raw := e.do(t, method, path, body)
	if code != want {
		t.Fatalf("%s %s %s: code %d, want %d, body %s", method, path, body, code, want, raw)
	}
	return raw
}

type stateResp struct {
	session.Snapshot
	Terminals []int `json:"terminals"`
	Created   int   `json:"created"`
}

func decodeState(t *testing.T, raw []byte) stateResp {
	t.Helper()
	var s stateResp
	if err := json.Unmarshal(raw, &s); err != nil {
		t.Fatalf("decode state %s: %v", raw, err)
	}
	return s
}

func (e *testEnv) state(t *testing.T) stateResp {
	t.Helper()
	return decodeState(t, e.mustDo(t, 200, "GET", "/api/state", ""))
}

// rawResult returns the raw JSON of the "result" key. It fails when the
// key is missing.
func rawResult(t *testing.T, raw []byte) string {
	t.Helper()
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatalf("decode %s: %v", raw, err)
	}
	r, ok := m["result"]
	if !ok {
		t.Fatalf("no result key in %s", raw)
	}
	return string(r)
}

func errorText(t *testing.T, raw []byte) string {
	t.Helper()
	var m struct {
		Error string `json:"error"`
	}
	if err := json.Unmarshal(raw, &m); err != nil || m.Error == "" {
		t.Fatalf("not an error body: %s (%v)", raw, err)
	}
	return m.Error
}

// sseStream reads server-sent events in the background.
type sseStream struct {
	events   chan []byte // data of "state" events
	comments chan string
	errc     chan error
}

func (e *testEnv) openEvents(t *testing.T) *sseStream {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	req, err := http.NewRequestWithContext(ctx, "GET", e.base+"/api/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 200 {
		t.Fatalf("events: code %d", resp.StatusCode)
	}
	if ct := resp.Header.Get("Content-Type"); ct != "text/event-stream" {
		t.Fatalf("events: content type %q", ct)
	}
	s := &sseStream{events: make(chan []byte, 100), comments: make(chan string, 100), errc: make(chan error, 1)}
	go func() {
		defer func() { _ = resp.Body.Close() }()
		sc := bufio.NewScanner(resp.Body)
		sc.Buffer(make([]byte, 64*1024), 4<<20)
		var name string
		var data []byte
		for sc.Scan() {
			line := sc.Text()
			switch {
			case line == "":
				if name == "state" {
					s.events <- data
				}
				name, data = "", nil
			case strings.HasPrefix(line, ":"):
				s.comments <- line
			case strings.HasPrefix(line, "event: "):
				name = strings.TrimPrefix(line, "event: ")
			case strings.HasPrefix(line, "data: "):
				data = append(data, strings.TrimPrefix(line, "data: ")...)
			}
		}
		s.errc <- sc.Err()
	}()
	return s
}

func (s *sseStream) next(t *testing.T) []byte {
	t.Helper()
	select {
	case ev := <-s.events:
		return ev
	case err := <-s.errc:
		t.Fatalf("event stream ended: %v", err)
	case <-time.After(waitLimit):
		t.Fatal("no event")
	}
	return nil
}

// until reads events until ok returns true and returns all events read.
func (s *sseStream) until(t *testing.T, ok func(stateResp) bool) [][]byte {
	t.Helper()
	var all [][]byte
	for {
		raw := s.next(t)
		all = append(all, raw)
		if ok(decodeState(t, raw)) {
			return all
		}
	}
}

func TestExamPayload(t *testing.T) {
	e := newEnv(t, envOpts{})
	raw := e.mustDo(t, 200, "GET", "/api/exam", "")
	var p struct {
		Name              string `json:"name"`
		ID                string `json:"id"`
		Number            string `json:"number"`
		TotalPoints       int    `json:"total_points"`
		PassingPercentage int    `json:"passing_percentage"`
		Questions         []struct {
			Number int    `json:"number"`
			Title  string `json:"title"`
			Points int    `json:"points"`
			Domain string `json:"domain"`
			HTML   string `json:"html"`
		} `json:"questions"`
		Docs []struct {
			Title string `json:"title"`
			URL   string `json:"url"`
		} `json:"docs"`
	}
	if err := json.Unmarshal(raw, &p); err != nil {
		t.Fatal(err)
	}
	ex := loadExam(t)
	if p.Name != ex.Config.Name || p.ID != ex.Config.ID || p.Number != ex.Number ||
		p.TotalPoints != ex.Config.TotalPoints || p.PassingPercentage != ex.Config.PassingPercentage {
		t.Fatalf("metadata: %+v", p)
	}
	if len(p.Questions) != 11 {
		t.Fatalf("questions = %d, want 11", len(p.Questions))
	}
	for i, q := range p.Questions {
		want := ex.Questions[i]
		if q.Number != want.Number || q.Title != want.Title || q.Points != want.Points ||
			q.Domain != want.Domain || q.HTML != want.HTML || q.HTML == "" {
			t.Errorf("question %d: %+v", i+1, q)
		}
	}
	if len(p.Docs) != 8 || p.Docs[0].URL != "https://kubernetes.io/docs/" || p.Docs[0].Title == "" {
		t.Fatalf("docs: %+v", p.Docs)
	}
	for i, d := range p.Docs {
		if d.Title != DocsLinks[i].Title || d.URL != DocsLinks[i].URL {
			t.Errorf("doc %d: %+v", i, d)
		}
	}
	if ct := mustHeader(t, e, "/api/exam", "Content-Type"); ct != "application/json" {
		t.Fatalf("content type %q", ct)
	}
}

func mustHeader(t *testing.T, e *testEnv, path, key string) string {
	t.Helper()
	resp, err := e.client.Get(e.base + path)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	return resp.Header.Get(key)
}

func TestDocsLinks(t *testing.T) {
	want := []string{
		"https://kubernetes.io/docs/",
		"https://kubernetes.io/blog/",
		"https://falco.org/docs/",
		"https://etcd.io/docs/",
		"https://kubernetes-sigs.github.io/bom/cli-reference/",
		"https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/",
		"https://docs.cilium.io/",
		"https://istio.io/latest/docs/",
	}
	titles := []string{
		"Kubernetes Documentation", "Kubernetes Blog", "Falco", "etcd",
		"bom CLI reference", "ingress-nginx configuration", "Cilium", "Istio",
	}
	if len(DocsLinks) != len(want) {
		t.Fatalf("len = %d", len(DocsLinks))
	}
	for i, l := range DocsLinks {
		if l.URL != want[i] || l.Title != titles[i] {
			t.Errorf("link %d: %+v", i, l)
		}
	}
}

func TestStateAndNavigation(t *testing.T) {
	e := newEnv(t, envOpts{})
	s := e.state(t)
	if s.Status != session.StatusRunning || s.Current != 1 || !slices.Equal(s.Terminals, []int{1}) {
		t.Fatalf("initial state: %+v", s)
	}

	s = decodeState(t, e.mustDo(t, 200, "POST", "/api/current", `{"number":3}`))
	if s.Current != 3 || !slices.Equal(s.Terminals, []int{1}) {
		t.Fatalf("answer of current: %+v", s)
	}
	s = e.state(t)
	if s.Current != 3 || !slices.Contains(s.Visited, 3) {
		t.Fatalf("state after current: %+v", s)
	}

	s = decodeState(t, e.mustDo(t, 200, "POST", "/api/flag", `{"number":3,"flagged":true}`))
	if !slices.Equal(s.Flagged, []int{3}) {
		t.Fatalf("flagged = %v", s.Flagged)
	}
	s = decodeState(t, e.mustDo(t, 200, "POST", "/api/flag", `{"number":3,"flagged":false}`))
	if len(s.Flagged) != 0 {
		t.Fatalf("flagged after clear = %v", s.Flagged)
	}

	for _, c := range []struct{ path, body string }{
		{"/api/current", `{"number":99}`},
		{"/api/current", `{"number":0}`},
		{"/api/current", `{"number":"3"}`},
		{"/api/current", `{"number":3.5}`},
		{"/api/current", `{}`},
		{"/api/current", `{"number":3,"extra":1}`},
		{"/api/current", `{"number":3}{}`},
		{"/api/current", `{`},
		{"/api/current", ``},
		{"/api/flag", `{"number":99,"flagged":true}`},
		{"/api/flag", `{"number":3}`},
		{"/api/flag", `{"flagged":true}`},
		{"/api/end", `{"reason":"timeout"}`},
	} {
		code, raw := e.do(t, "POST", c.path, c.body)
		if code != 400 {
			t.Errorf("%s %s: code %d, body %s", c.path, c.body, code, raw)
			continue
		}
		errorText(t, raw)
	}
	if s := e.state(t); s.Current != 3 || s.Status != session.StatusRunning {
		t.Fatalf("bad requests changed the state: %+v", s)
	}
}

func TestPauseResume(t *testing.T) {
	e := newEnv(t, envOpts{})
	s := decodeState(t, e.mustDo(t, 200, "POST", "/api/pause", `{}`))
	if s.Status != session.StatusPaused {
		t.Fatalf("after pause: %+v", s)
	}
	errorText(t, e.mustDo(t, 409, "POST", "/api/pause", `{}`))
	s = decodeState(t, e.mustDo(t, 200, "POST", "/api/resume", ``))
	if s.Status != session.StatusRunning {
		t.Fatalf("after resume: %+v", s)
	}

	strict := newEnv(t, envOpts{mode: session.ModeStrict})
	errorText(t, strict.mustDo(t, 409, "POST", "/api/pause", `{}`))
	errorText(t, strict.mustDo(t, 409, "POST", "/api/resume", `{}`))
	if s := strict.state(t); s.Status != session.StatusRunning {
		t.Fatalf("strict status: %s", s.Status)
	}
}

func TestEndAndResult(t *testing.T) {
	e := newEnv(t, envOpts{})
	s := decodeState(t, e.mustDo(t, 200, "POST", "/api/end", `{}`))
	if s.Status != session.StatusScoring && s.Status != session.StatusEnded {
		t.Fatalf("after end: %+v", s)
	}
	e.sess.Wait()
	s = e.state(t)
	if s.Status != session.StatusEnded || s.EndReason != session.EndUser ||
		s.Result == nil || !s.Result.OK || s.Result.Total != 7 {
		t.Fatalf("after scoring: %+v", s)
	}
	// End is idempotent.
	e.mustDo(t, 200, "POST", "/api/end", `{}`)
}

func TestStrictResultHiddenOnAllRoutes(t *testing.T) {
	for _, res := range []scoring.Result{okResult(), failedResult()} {
		t.Run(strconv.FormatBool(res.OK), func(t *testing.T) {
			e := newEnv(t, envOpts{mode: session.ModeStrict})
			e.scorer.set(res)
			ev := e.openEvents(t)
			ev.next(t)

			endRaw := e.mustDo(t, 200, "POST", "/api/end", `{}`)
			if r := rawResult(t, endRaw); r != "null" {
				t.Fatalf("end answer result = %s", r)
			}
			events := ev.until(t, func(s stateResp) bool { return s.Status == session.StatusEnded })
			for _, raw := range events {
				if r := rawResult(t, raw); r != "null" {
					t.Fatalf("event result = %s", r)
				}
			}
			e.sess.Wait()
			stateRaw := e.mustDo(t, 200, "GET", "/api/state", "")
			if r := rawResult(t, stateRaw); r != "null" {
				t.Fatalf("state result = %s", r)
			}
			if s := decodeState(t, stateRaw); s.Status != session.StatusEnded || s.ResultRevealed {
				t.Fatalf("state: %+v", s)
			}

			s := decodeState(t, e.mustDo(t, 200, "POST", "/api/reveal", `{}`))
			if !s.ResultRevealed || s.Result == nil || s.Result.OK != res.OK {
				t.Fatalf("after reveal: %+v", s)
			}
			ev.until(t, func(s stateResp) bool { return s.Result != nil && s.ResultRevealed })
			if s := e.state(t); s.Result == nil {
				t.Fatalf("state after reveal: %+v", s)
			}
		})
	}
}

func TestRevealBeforeEnd(t *testing.T) {
	e := newEnv(t, envOpts{mode: session.ModeStrict})
	errorText(t, e.mustDo(t, 409, "POST", "/api/reveal", `{}`))
}

func TestRetryOnlyAfterFailure(t *testing.T) {
	e := newEnv(t, envOpts{})
	errorText(t, e.mustDo(t, 409, "POST", "/api/score/retry", `{}`)) // still running
	e.scorer.set(failedResult())
	e.mustDo(t, 200, "POST", "/api/end", `{}`)
	e.sess.Wait()
	if s := e.state(t); s.Result == nil || s.Result.OK {
		t.Fatalf("want failed result: %+v", s)
	}

	e.scorer.set(okResult())
	e.mustDo(t, 200, "POST", "/api/score/retry", `{}`)
	e.sess.Wait()
	if s := e.state(t); s.Result == nil || !s.Result.OK {
		t.Fatalf("want good result: %+v", s)
	}
	errorText(t, e.mustDo(t, 409, "POST", "/api/score/retry", `{}`))
}

func TestRetryRefusedBeforeRevealInStrict(t *testing.T) {
	e := newEnv(t, envOpts{mode: session.ModeStrict})
	e.scorer.set(failedResult())
	e.mustDo(t, 200, "POST", "/api/end", `{}`)
	e.sess.Wait()
	errorText(t, e.mustDo(t, 409, "POST", "/api/score/retry", `{}`))
}

func TestEventsStream(t *testing.T) {
	e := newEnv(t, envOpts{})
	ev := e.openEvents(t)
	first := decodeState(t, ev.next(t))
	if first.Status != session.StatusRunning || !slices.Equal(first.Terminals, []int{1}) || len(first.Flagged) != 0 {
		t.Fatalf("first event: %+v", first)
	}

	e.mustDo(t, 200, "POST", "/api/flag", `{"number":3,"flagged":true}`)
	ev.until(t, func(s stateResp) bool { return slices.Equal(s.Flagged, []int{3}) })

	// A terminal list change is an event too.
	e.mustDo(t, 200, "POST", "/api/terminals", `{}`)
	ev.until(t, func(s stateResp) bool { return slices.Equal(s.Terminals, []int{1, 2}) })
	e.mustDo(t, 200, "DELETE", "/api/terminals/2", "")
	ev.until(t, func(s stateResp) bool { return slices.Equal(s.Terminals, []int{1}) })
}

func TestEventsKeepAlive(t *testing.T) {
	old := keepAliveInterval
	keepAliveInterval = 20 * time.Millisecond
	t.Cleanup(func() { keepAliveInterval = old })

	e := newEnv(t, envOpts{})
	ev := e.openEvents(t)
	ev.next(t)
	select {
	case c := <-ev.comments:
		if !strings.HasPrefix(c, ":") {
			t.Fatalf("comment %q", c)
		}
	case <-time.After(waitLimit):
		t.Fatal("no keep-alive comment")
	}
}

// A client that never reads its event stream must not block state changes.
func TestEventsSlowClientDoesNotBlock(t *testing.T) {
	e := newEnv(t, envOpts{})
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	req, _ := http.NewRequestWithContext(ctx, "GET", e.base+"/api/events", nil)
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = resp.Body.Close() })

	done := make(chan struct{})
	go func() {
		defer close(done)
		for i := range 200 {
			if err := e.sess.SetFlag(i%11+1, i%2 == 0); err != nil {
				t.Error(err)
				return
			}
		}
	}()
	select {
	case <-done:
	case <-time.After(waitLimit):
		t.Fatal("state changes blocked by an event client that does not read")
	}
}

func TestTerminalsCRUD(t *testing.T) {
	e := newEnv(t, envOpts{})
	s := decodeState(t, e.mustDo(t, 200, "POST", "/api/terminals", `{}`))
	if s.Created != 2 || !slices.Equal(s.Terminals, []int{1, 2}) || s.Status != session.StatusRunning {
		t.Fatalf("create: %+v", s)
	}
	s = decodeState(t, e.mustDo(t, 200, "DELETE", "/api/terminals/2", ""))
	if !slices.Equal(s.Terminals, []int{1}) {
		t.Fatalf("after delete: %+v", s)
	}
	errorText(t, e.mustDo(t, 409, "DELETE", "/api/terminals/1", ""))
	errorText(t, e.mustDo(t, 404, "DELETE", "/api/terminals/2", ""))
	errorText(t, e.mustDo(t, 400, "DELETE", "/api/terminals/abc", ""))

	for range term.MaxTerminals - 1 {
		e.mustDo(t, 200, "POST", "/api/terminals", ``)
	}
	errorText(t, e.mustDo(t, 409, "POST", "/api/terminals", `{}`))
	if s := e.state(t); len(s.Terminals) != term.MaxTerminals {
		t.Fatalf("terminals = %v", s.Terminals)
	}
}

func TestRouting(t *testing.T) {
	e := newEnv(t, envOpts{})
	code, raw := e.do(t, "GET", "/api/nope", "")
	if code != 404 {
		t.Fatalf("unknown api path: %d", code)
	}
	errorText(t, raw)
	errorText(t, e.mustDo(t, 404, "POST", "/api/nope", `{}`))

	for _, c := range []struct{ method, path string }{
		{"GET", "/api/current"},
		{"POST", "/api/state"},
		{"POST", "/api/exam"},
		{"POST", "/api/events"},
		{"GET", "/api/pause"},
		{"GET", "/api/terminals"},
		{"POST", "/api/terminals/2"},
		{"POST", "/ws/term/1"},
		{"POST", "/"},
	} {
		if code, raw := e.do(t, c.method, c.path, ""); code != 405 {
			t.Errorf("%s %s: code %d, body %s", c.method, c.path, code, raw)
		}
	}
}

func TestStaticIndex(t *testing.T) {
	e := newEnv(t, envOpts{})
	want, err := fs.ReadFile(web.FS, "index.html")
	if err != nil {
		t.Fatal(err)
	}
	resp, err := e.client.Get(e.base + "/")
	if err != nil {
		t.Fatal(err)
	}
	got, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !bytes.Equal(got, want) {
		t.Fatalf("code %d body %q", resp.StatusCode, got)
	}
	if ct := resp.Header.Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Fatalf("content type %q", ct)
	}
	if csp := resp.Header.Get("Content-Security-Policy"); csp == "" {
		t.Fatal("no security headers on /")
	}
}

func TestStaticFiles(t *testing.T) {
	e := newEnv(t, envOpts{static: fstest.MapFS{
		"index.html": {Data: []byte("<!doctype html>")},
		"js/app.js":  {Data: []byte("export {};\n")},
		"app.css":    {Data: []byte("body{}\n")},
	}})
	for _, c := range []struct {
		path string
		code int
		body string
	}{
		{"/static/js/app.js", 200, "export {};\n"},
		{"/static/app.css", 200, "body{}\n"},
		{"/static/js/", 404, ""},
		{"/static/js", 404, ""},
		{"/static/", 404, ""},
		{"/static/nope.js", 404, ""},
	} {
		resp, err := e.client.Get(e.base + c.path)
		if err != nil {
			t.Fatal(err)
		}
		got, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != c.code || (c.body != "" && string(got) != c.body) {
			t.Errorf("%s: code %d body %q", c.path, resp.StatusCode, got)
		}
	}
}

// Every route sits behind secure: without the cookie, all answer 403.
func TestRoutesNeedCookie(t *testing.T) {
	e := newEnv(t, envOpts{})
	bare := &http.Client{}
	for _, p := range []string{"/", "/api/exam", "/api/state", "/api/events", "/static/index.html", "/ws/term/1", "/api/nope"} {
		resp, err := bare.Get(e.base + p)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != 403 {
			t.Errorf("%s: code %d", p, resp.StatusCode)
		}
	}
}

// logRecorder collects log lines from several goroutines.
type logRecorder struct {
	mu    sync.Mutex
	lines []string
}

func (l *logRecorder) logf(format string, args ...any) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.lines = append(l.lines, fmt.Sprintf(format, args...))
}

func (l *logRecorder) get() []string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return slices.Clone(l.lines)
}

// waitLines waits until the recorded lines equal want.
func (l *logRecorder) waitLines(t *testing.T, want []string) {
	t.Helper()
	deadline := time.Now().Add(waitLimit)
	for !slices.Equal(l.get(), want) {
		if time.Now().After(deadline) {
			t.Fatalf("log lines %q, want %q", l.get(), want)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestEventsLogBrowserConnects(t *testing.T) {
	rec := &logRecorder{}
	e := newEnv(t, envOpts{logf: rec.logf})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", e.base+"/api/events", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != 200 {
		t.Fatalf("events: code %d", resp.StatusCode)
	}
	rec.waitLines(t, []string{"Browser connected."})

	cancel()
	rec.waitLines(t, []string{"Browser connected.", "Browser disconnected."})
}

func TestNilLogfIsAllowed(t *testing.T) {
	e := newEnv(t, envOpts{})
	ev := e.openEvents(t)
	ev.next(t)
}
