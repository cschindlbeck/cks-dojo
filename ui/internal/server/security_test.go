package server

import (
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const (
	testPort  = 4321
	otherPort = 4322
)

var (
	goodHost   = "127.0.0.1:4321"
	goodOrigin = "http://127.0.0.1:4321"
)

func okHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
}

const testToken = "test-token-value"

func newReq(method, target string, body string) *http.Request {
	r := httptest.NewRequest(method, target, strings.NewReader(body))
	r.Host = goodHost
	return r
}

func withCookie(r *http.Request) *http.Request {
	r.AddCookie(&http.Cookie{Name: CookieName(testPort), Value: testToken})
	return r
}

func serve(r *http.Request) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	secure(testToken, testPort, okHandler()).ServeHTTP(rec, r)
	return rec
}

func TestTokenExchange(t *testing.T) {
	rec := serve(newReq("GET", "/?token="+testToken, ""))
	if rec.Code != http.StatusSeeOther {
		t.Fatalf("code = %d", rec.Code)
	}
	if loc := rec.Header().Get("Location"); loc != "/" {
		t.Fatalf("location = %q", loc)
	}
	cs := rec.Result().Cookies()
	if len(cs) != 1 {
		t.Fatalf("cookies = %v", cs)
	}
	c := cs[0]
	if c.Name != "cksdojo_4321" || c.Value != testToken || !c.HttpOnly ||
		c.SameSite != http.SameSiteStrictMode || c.Path != "/" || c.Secure ||
		c.MaxAge != 0 || !c.Expires.IsZero() {
		t.Fatalf("bad cookie: %+v", c)
	}
}

func TestWrongToken(t *testing.T) {
	// A wrong or old token gets the same hint as a missing cookie.
	rec := serve(newReq("GET", "/?token=nope", ""))
	if rec.Code != 403 || len(rec.Result().Cookies()) != 0 {
		t.Fatalf("code = %d", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "Open the URL that cks-dojo printed in the terminal.") {
		t.Errorf("body = %q", rec.Body.String())
	}
	// A valid cookie does not rescue a wrong token, and gets no new cookie.
	rec = serve(withCookie(newReq("GET", "/?token=nope", "")))
	if rec.Code != 403 {
		t.Fatalf("code with cookie = %d", rec.Code)
	}
	if sc := rec.Header().Values("Set-Cookie"); len(sc) != 0 {
		t.Fatalf("Set-Cookie with cookie = %q, want none", sc)
	}
}

func TestNoCookie(t *testing.T) {
	rec := serve(newReq("GET", "/api/x", ""))
	if rec.Code != 403 {
		t.Fatalf("code = %d", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "Open the URL that cks-dojo printed in the terminal.") {
		t.Fatalf("body = %q", rec.Body.String())
	}
	rec = serve(newReq("GET", "/", ""))
	if rec.Code != 403 {
		t.Fatalf("code for / = %d", rec.Code)
	}
	r := newReq("GET", "/api/x", "")
	r.AddCookie(&http.Cookie{Name: CookieName(testPort), Value: "wrong"})
	if rec := serve(r); rec.Code != 403 {
		t.Fatalf("wrong cookie code = %d", rec.Code)
	}
}

func TestCookieGrantsAccess(t *testing.T) {
	rec := serve(withCookie(newReq("GET", "/", "")))
	if rec.Code != 200 {
		t.Fatalf("code = %d", rec.Code)
	}
}

func TestBadHost(t *testing.T) {
	for _, host := range []string{
		"localhost:4321", "evil.example:4321", "127.0.0.1:4322", "",
		"127.0.0.1.:4321", "[::1]:4321", "127.0.0.1", "LOCALHOST:4321",
	} {
		r := withCookie(newReq("GET", "/", ""))
		r.Host = host
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("host %q: code = %d", host, rec.Code)
		}
		r = newReq("GET", "/?token="+testToken, "")
		r.Host = host
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("host %q token exchange: code = %d", host, rec.Code)
		}
	}
}

func TestOriginOnPost(t *testing.T) {
	cases := []struct {
		name, origin string
		set          bool
		want         int
	}{
		{"missing", "", false, 403},
		{"foreign", "http://evil.example", true, 403},
		{"other port", "http://127.0.0.1:4322", true, 403},
		{"null", "null", true, 403},
		{"good", goodOrigin, true, 200},
	}
	for _, c := range cases {
		r := withCookie(newReq("POST", "/api/x", `{}`))
		r.Header.Set("Content-Type", "application/json")
		if c.set {
			r.Header.Set("Origin", c.origin)
		}
		if rec := serve(r); rec.Code != c.want {
			t.Errorf("%s: code = %d, want %d", c.name, rec.Code, c.want)
		}
	}
}

func TestOriginOnOtherMethods(t *testing.T) {
	for _, m := range []string{"PUT", "PATCH", "DELETE", "OPTIONS"} {
		r := withCookie(newReq(m, "/api/x", ""))
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("%s without origin: code = %d", m, rec.Code)
		}
	}
}

func TestOriginOnWebSocketUpgrade(t *testing.T) {
	for _, origin := range []string{"", "http://evil.example"} {
		r := withCookie(newReq("GET", "/ws", ""))
		r.Header.Set("Connection", "Upgrade")
		r.Header.Set("Upgrade", "WebSocket")
		if origin != "" {
			r.Header.Set("Origin", origin)
		}
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("origin %q: code = %d", origin, rec.Code)
		}
	}
	// HEAD and a token list in Upgrade count as an upgrade too.
	for _, m := range []string{"GET", "HEAD"} {
		r := withCookie(newReq(m, "/ws", ""))
		r.Header.Set("Connection", "Upgrade")
		r.Header.Set("Upgrade", "h2c, websocket")
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("%s with Upgrade: h2c, websocket, no origin: code = %d", m, rec.Code)
		}
	}
	r := withCookie(newReq("GET", "/ws", ""))
	r.Header.Set("Upgrade", "websocket")
	r.Header.Set("Origin", goodOrigin)
	if rec := serve(r); rec.Code != 200 {
		t.Errorf("good origin: code = %d", rec.Code)
	}
}

func TestSecFetchSite(t *testing.T) {
	for _, v := range []string{"cross-site", "same-site", "none"} {
		r := withCookie(newReq("POST", "/api/x", `{}`))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Origin", goodOrigin)
		r.Header.Set("Sec-Fetch-Site", v)
		if rec := serve(r); rec.Code != 403 {
			t.Errorf("%s: code = %d", v, rec.Code)
		}
	}
	r := withCookie(newReq("POST", "/api/x", `{}`))
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Origin", goodOrigin)
	r.Header.Set("Sec-Fetch-Site", "same-origin")
	if rec := serve(r); rec.Code != 200 {
		t.Errorf("same-origin: code = %d", rec.Code)
	}
}

func TestContentType(t *testing.T) {
	cases := []struct {
		method, ct, body string
		want             int
	}{
		{"POST", "text/plain", "x", 415},
		{"POST", "", "x", 415},
		{"PUT", "text/plain", "x", 415},
		{"PATCH", "text/plain", "x", 415},
		{"DELETE", "text/plain", "x", 415},
		{"POST", "application/json", "{}", 200},
		{"POST", "application/json; charset=utf-8", "{}", 200},
		{"POST", "Application/JSON", "{}", 200},
		{"POST", "", "", 200}, // no body, no check
	}
	for _, c := range cases {
		r := withCookie(newReq(c.method, "/api/x", c.body))
		r.Header.Set("Origin", goodOrigin)
		if c.ct != "" {
			r.Header.Set("Content-Type", c.ct)
		}
		if rec := serve(r); rec.Code != c.want {
			t.Errorf("%s %q body %q: code = %d, want %d", c.method, c.ct, c.body, rec.Code, c.want)
		}
	}
	// A chunked body has no known length (ContentLength -1). It is checked too.
	r := withCookie(newReq("POST", "/api/x", "x"))
	r.ContentLength = -1
	r.Header.Set("Origin", goodOrigin)
	r.Header.Set("Content-Type", "text/plain")
	if rec := serve(r); rec.Code != 415 {
		t.Errorf("chunked text/plain: code = %d, want 415", rec.Code)
	}
}

func TestBodyLimit(t *testing.T) {
	var readErr error
	h := secure(testToken, testPort, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		buf := make([]byte, 2<<20)
		n := 0
		for readErr == nil {
			var m int
			m, readErr = r.Body.Read(buf[n:])
			n += m
		}
	}))
	r := withCookie(newReq("POST", "/api/x", strings.Repeat("a", 2<<20)))
	r.Header.Set("Origin", goodOrigin)
	r.Header.Set("Content-Type", "application/json")
	h.ServeHTTP(httptest.NewRecorder(), r)
	if readErr == nil || readErr.Error() != "http: request body too large" {
		t.Fatalf("readErr = %v", readErr)
	}
}

func allCases() []*http.Request {
	var rs []*http.Request
	rs = append(rs, newReq("GET", "/?token="+testToken, ""))
	rs = append(rs, newReq("GET", "/?token=bad", ""))
	rs = append(rs, newReq("GET", "/x", ""))
	rs = append(rs, withCookie(newReq("GET", "/x", "")))
	bad := withCookie(newReq("GET", "/x", ""))
	bad.Host = "evil.example"
	rs = append(rs, bad)
	p := withCookie(newReq("POST", "/x", "x"))
	p.Header.Set("Origin", goodOrigin)
	p.Header.Set("Content-Type", "text/plain")
	rs = append(rs, p)
	o := withCookie(newReq("OPTIONS", "/x", ""))
	o.Header.Set("Origin", "http://evil.example")
	o.Header.Set("Access-Control-Request-Method", "POST")
	rs = append(rs, o)
	o2 := withCookie(newReq("OPTIONS", "/x", ""))
	o2.Header.Set("Origin", goodOrigin)
	o2.Header.Set("Access-Control-Request-Method", "POST")
	rs = append(rs, o2)
	return rs
}

func TestNoCORSHeaders(t *testing.T) {
	for i, r := range allCases() {
		rec := serve(r)
		for k := range rec.Header() {
			if strings.HasPrefix(strings.ToLower(k), "access-control-") {
				t.Errorf("case %d: header %s", i, k)
			}
		}
	}
}

func TestSecurityHeaders(t *testing.T) {
	for i, r := range allCases() {
		rec := serve(r)
		h := rec.Header()
		csp := h.Get("Content-Security-Policy")
		if csp != "default-src 'self'; connect-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'" {
			t.Errorf("case %d (%d): csp = %q", i, rec.Code, csp)
		}
		if h.Get("X-Content-Type-Options") != "nosniff" ||
			h.Get("Referrer-Policy") != "no-referrer" ||
			h.Get("Cache-Control") != "no-store" {
			t.Errorf("case %d (%d): headers = %v", i, rec.Code, h)
		}
	}
}

func TestBadHostHasHeaders(t *testing.T) {
	r := newReq("GET", "/", "")
	r.Host = "evil.example"
	rec := serve(r)
	if rec.Code != 403 || rec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("code %d headers %v", rec.Code, rec.Header())
	}
}

func TestNextNotReachedOnFailure(t *testing.T) {
	// Indexes into allCases of the two valid requests that must reach next:
	// a GET with the cookie, and an OPTIONS with cookie and good Origin.
	// Case 5 (text/plain POST, answered 415) must not.
	valid := map[int]bool{3: true, 7: true}
	for i, r := range allCases() {
		called := false
		h := secure(testToken, testPort, http.HandlerFunc(func(http.ResponseWriter, *http.Request) { called = true }))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, r)
		if called != valid[i] {
			t.Errorf("case %d (%s %s, code %d): next reached = %v, want %v", i, r.Method, r.URL, rec.Code, called, valid[i])
		}
		if i == 5 && rec.Code != http.StatusUnsupportedMediaType {
			t.Errorf("case 5: code = %d, want 415", rec.Code)
		}
	}
}

func TestTokenLengthAndUniqueness(t *testing.T) {
	a, err := NewToken()
	if err != nil {
		t.Fatal(err)
	}
	b, _ := NewToken()
	if a == b {
		t.Fatal("tokens equal")
	}
	raw, err := base64.RawURLEncoding.DecodeString(a)
	if err != nil || len(raw) != 32 {
		t.Fatalf("decode: %v len %d", err, len(raw))
	}
}

func TestCookieName(t *testing.T) {
	if CookieName(otherPort) != "cksdojo_4322" {
		t.Fatal(CookieName(otherPort))
	}
}
