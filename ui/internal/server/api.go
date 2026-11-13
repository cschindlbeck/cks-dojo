package server

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"cks-dojo/ui/internal/exam"
	"cks-dojo/ui/internal/session"
	"cks-dojo/ui/internal/term"
)

// Link is one entry of the Docs menu.
type Link struct {
	Title string `json:"title"`
	URL   string `json:"url"`
}

// DocsLinks are the sites the real exam allows, the same for all CKS exams.
var DocsLinks = []Link{
	{"Kubernetes Documentation", "https://kubernetes.io/docs/"},
	{"Kubernetes Blog", "https://kubernetes.io/blog/"},
	{"Falco", "https://falco.org/docs/"},
	{"etcd", "https://etcd.io/docs/"},
	{"bom CLI reference", "https://kubernetes-sigs.github.io/bom/cli-reference/"},
	{"ingress-nginx configuration", "https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/"},
	{"Cilium", "https://docs.cilium.io/"},
	{"Istio", "https://istio.io/latest/docs/"},
}

// Deps are the parts the server connects. Port is the listener port, used by
// the Host, Origin and cookie checks. Static holds index.html and the assets.
// Logf gets server events for the server terminal; nil means no log.
type Deps struct {
	Exam    *exam.Exam
	Session *session.Manager
	Terms   *term.Manager
	Token   string
	Port    int
	Static  fs.FS
	Logf    func(format string, args ...any)
}

// keepAliveInterval is the time between comment lines on the event stream.
// A variable, so tests can shorten it.
var keepAliveInterval = 15 * time.Second

type server struct {
	d         Deps
	examJSON  []byte
	termsSubs notifier
}

// New returns the HTTP handler with all routes of the exam UI. Every route
// sits behind secure.
func New(d Deps) http.Handler {
	s := &server{d: d, examJSON: examPayload(d.Exam)}
	d.Terms.OnChange(s.termsSubs.notify)

	mux := http.NewServeMux()
	route(mux, "/api/exam", map[string]http.HandlerFunc{"GET": s.handleExam})
	route(mux, "/api/state", map[string]http.HandlerFunc{"GET": s.handleState})
	route(mux, "/api/events", map[string]http.HandlerFunc{"GET": s.handleEvents})
	route(mux, "/api/current", map[string]http.HandlerFunc{"POST": s.handleCurrent})
	route(mux, "/api/flag", map[string]http.HandlerFunc{"POST": s.handleFlag})
	route(mux, "/api/pause", map[string]http.HandlerFunc{"POST": s.action(d.Session.Pause)})
	route(mux, "/api/resume", map[string]http.HandlerFunc{"POST": s.action(d.Session.Resume)})
	route(mux, "/api/end", map[string]http.HandlerFunc{"POST": s.action(func() error { return d.Session.End(session.EndUser) })})
	route(mux, "/api/reveal", map[string]http.HandlerFunc{"POST": s.action(d.Session.Reveal)})
	route(mux, "/api/score/retry", map[string]http.HandlerFunc{"POST": s.action(d.Session.RetryScoring)})
	route(mux, "/api/terminals", map[string]http.HandlerFunc{"POST": s.handleCreateTerminal})
	route(mux, "/api/terminals/{id}", map[string]http.HandlerFunc{"DELETE": s.handleDeleteTerminal})
	route(mux, "/ws/term/{id}", map[string]http.HandlerFunc{"GET": s.handleTerm})
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "not found")
	})
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		http.ServeFileFS(w, r, d.Static, "index.html")
	})
	mux.Handle("GET /static/", staticFiles(d.Static))

	return secure(d.Token, d.Port, mux)
}

// route registers one handler per method for path, and a 405 answer for the
// other methods. The explicit 405 is needed because the /api/ catch-all
// would otherwise answer 404.
func route(mux *http.ServeMux, path string, byMethod map[string]http.HandlerFunc) {
	var allow []string
	for method, h := range byMethod {
		mux.HandleFunc(method+" "+path, h)
		allow = append(allow, method)
		if method == http.MethodGet {
			allow = append(allow, http.MethodHead)
		}
	}
	allowed := strings.Join(allow, ", ")
	mux.HandleFunc(path, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Allow", allowed)
		writeError(w, http.StatusMethodNotAllowed, "method not allowed")
	})
}

// staticFiles serves fsys under /static/. Directories are 404, so there is
// no listing and no index.html fallback.
func staticFiles(fsys fs.FS) http.Handler {
	files := http.FileServerFS(fsys)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name := strings.TrimPrefix(r.URL.Path, "/static/")
		st, err := fs.Stat(fsys, name)
		if err != nil || st.IsDir() {
			http.NotFound(w, r)
			return
		}
		r2 := r.Clone(r.Context())
		r2.URL.Path = "/" + name
		r2.URL.RawPath = ""
		files.ServeHTTP(w, r2)
	})
}

func examPayload(e *exam.Exam) []byte {
	type question struct {
		Number int    `json:"number"`
		Title  string `json:"title"`
		Points int    `json:"points"`
		Domain string `json:"domain"`
		HTML   string `json:"html"`
	}
	qs := make([]question, len(e.Questions))
	for i, q := range e.Questions {
		qs[i] = question{Number: q.Number, Title: q.Title, Points: q.Points, Domain: q.Domain, HTML: q.HTML}
	}
	raw, err := json.Marshal(struct {
		Name              string     `json:"name"`
		ID                string     `json:"id"`
		Number            string     `json:"number"`
		TotalPoints       int        `json:"total_points"`
		PassingPercentage int        `json:"passing_percentage"`
		Questions         []question `json:"questions"`
		Docs              []Link     `json:"docs"`
	}{e.Config.Name, e.Config.ID, e.Number, e.Config.TotalPoints, e.Config.PassingPercentage, qs, DocsLinks})
	if err != nil {
		panic(fmt.Sprintf("server: encode exam: %v", err)) // only strings and ints, cannot fail
	}
	return raw
}

// stateJSON is the session snapshot plus the terminal list, as one object.
type stateJSON struct {
	session.Snapshot
	Terminals []int `json:"terminals"`
	Created   int   `json:"created,omitempty"`
}

// state reads the result only through Session.Snapshot, which hides it in
// strict mode until reveal.
func (s *server) state() stateJSON {
	ids := s.d.Terms.List()
	if ids == nil {
		ids = []int{}
	}
	return stateJSON{Snapshot: s.d.Session.Snapshot(), Terminals: ids}
}

func (s *server) handleExam(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write(s.examJSON)
}

func (s *server) handleState(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.state())
}

func (s *server) handleCurrent(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Number *int `json:"number"`
	}
	if err := decodeBody(r, &body, false); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if body.Number == nil {
		writeError(w, http.StatusBadRequest, "number is required")
		return
	}
	s.answer(w, s.d.Session.SetCurrent(*body.Number))
}

func (s *server) handleFlag(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Number  *int  `json:"number"`
		Flagged *bool `json:"flagged"`
	}
	if err := decodeBody(r, &body, false); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if body.Number == nil || body.Flagged == nil {
		writeError(w, http.StatusBadRequest, "number and flagged are required")
		return
	}
	s.answer(w, s.d.Session.SetFlag(*body.Number, *body.Flagged))
}

// action handles a POST whose body is empty or {}.
func (s *server) action(f func() error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := decodeBody(r, &struct{}{}, true); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		s.answer(w, f())
	}
}

func (s *server) handleCreateTerminal(w http.ResponseWriter, r *http.Request) {
	if err := decodeBody(r, &struct{}{}, true); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	id, err := s.d.Terms.Create()
	if err != nil {
		writeError(w, statusOf(err), err.Error())
		return
	}
	st := s.state()
	st.Created = id
	writeJSON(w, http.StatusOK, st)
}

func (s *server) handleDeleteTerminal(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.PathValue("id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "terminal id must be an integer")
		return
	}
	s.answer(w, s.d.Terms.Close(id))
}

// answer writes the state after a successful change, or the error.
func (s *server) answer(w http.ResponseWriter, err error) {
	if err != nil {
		writeError(w, statusOf(err), err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.state())
}

func (s *server) handleEvents(w http.ResponseWriter, r *http.Request) {
	rc := http.NewResponseController(w)
	// A server-wide write timeout must not end the stream.
	_ = rc.SetWriteDeadline(time.Time{})

	sessCh, cancelSess := s.d.Session.Subscribe()
	defer cancelSess()
	termCh, cancelTerms := s.termsSubs.subscribe()
	defer cancelTerms()
	keepAlive := time.NewTicker(keepAliveInterval)
	defer keepAlive.Stop()
	s.logf("Browser connected.")
	defer s.logf("Browser disconnected.")

	w.Header().Set("Content-Type", "text/event-stream")
	w.WriteHeader(http.StatusOK)
	send := func() error {
		raw, err := json.Marshal(s.state())
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(w, "event: state\ndata: %s\n\n", raw); err != nil {
			return err
		}
		return rc.Flush()
	}
	if send() != nil {
		return
	}
	for {
		var err error
		select {
		case <-r.Context().Done():
			return
		case _, ok := <-sessCh:
			if !ok {
				return
			}
			err = send()
		case <-termCh:
			err = send()
		case <-keepAlive.C:
			if _, err = io.WriteString(w, ": keep-alive\n\n"); err == nil {
				err = rc.Flush()
			}
		}
		if err != nil {
			return
		}
	}
}

func (s *server) logf(format string, args ...any) {
	if s.d.Logf != nil {
		s.d.Logf(format, args...)
	}
}

// decodeBody reads one JSON object into dst. Unknown fields and trailing
// data are errors. With allowEmpty, an empty body is fine.
func decodeBody(r *http.Request, dst any, allowEmpty bool) error {
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		if errors.Is(err, io.EOF) {
			if allowEmpty {
				return nil
			}
			return errors.New("request body is empty")
		}
		return fmt.Errorf("invalid JSON body: %w", err)
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		return errors.New("invalid JSON body: data after the object")
	}
	return nil
}

func statusOf(err error) int {
	switch {
	case errors.Is(err, session.ErrBadQuestion):
		return http.StatusBadRequest
	case errors.Is(err, term.ErrNotFound):
		return http.StatusNotFound
	case errors.Is(err, session.ErrStrict), errors.Is(err, session.ErrBadState),
		errors.Is(err, term.ErrLimit), errors.Is(err, term.ErrFirstTerminal):
		return http.StatusConflict
	}
	return http.StatusInternalServerError
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	raw, err := json.Marshal(v)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "encode answer")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_, _ = w.Write(raw)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, struct {
		Error string `json:"error"`
	}{msg})
}

// notifier tells subscribers that something changed. A subscriber channel
// holds one signal, so notify never blocks.
type notifier struct {
	mu   sync.Mutex
	subs map[chan struct{}]struct{}
}

func (n *notifier) subscribe() (<-chan struct{}, func()) {
	c := make(chan struct{}, 1)
	n.mu.Lock()
	if n.subs == nil {
		n.subs = map[chan struct{}]struct{}{}
	}
	n.subs[c] = struct{}{}
	n.mu.Unlock()
	return c, func() {
		n.mu.Lock()
		delete(n.subs, c)
		n.mu.Unlock()
	}
}

func (n *notifier) notify() {
	n.mu.Lock()
	defer n.mu.Unlock()
	for c := range n.subs {
		select {
		case c <- struct{}{}:
		default:
		}
	}
}
