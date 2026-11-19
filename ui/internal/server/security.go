// Package server holds the HTTP layer of the exam UI.
//
// This file is the security boundary. The web terminal runs a shell with the
// candidate's rights, so every request passes the checks in secure first.
package server

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"fmt"
	"mime"
	"net/http"
	"strconv"
	"strings"
)

const (
	maxBodyBytes = 1 << 20
	// openURLHint answers a request without a valid token or cookie, for
	// example an old URL after a server restart.
	openURLHint = "Open the URL that cks-dojo printed in the terminal."
)

// NewToken returns 32 random bytes from the OS, base64url without padding.
func NewToken() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", fmt.Errorf("generate token: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// CookieName returns the name of the token cookie for a listener port.
func CookieName(port int) string {
	return "cksdojo_" + strconv.Itoa(port)
}

func equal(a, b string) bool {
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

func isUpgrade(r *http.Request) bool {
	for _, v := range r.Header.Values("Upgrade") {
		for _, tok := range strings.Split(v, ",") {
			if strings.EqualFold(strings.TrimSpace(tok), "websocket") {
				return true
			}
		}
	}
	return false
}

func setSecurityHeaders(h http.Header) {
	// xterm.js adds <style> elements and style attributes at runtime, so
	// inline styles are allowed. Scripts stay 'self' only.
	h.Set("Content-Security-Policy", "default-src 'self'; connect-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("Cache-Control", "no-store")
}

func deny(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(code)
	_, _ = w.Write([]byte(msg + "\n"))
}

// secure wraps next with the Host, token, Origin and Content-Type checks.
// port is the listener port. A request that fails a check never reaches next.
func secure(token string, port int, next http.Handler) http.Handler {
	wantHost := "127.0.0.1:" + strconv.Itoa(port)
	wantOrigin := "http://" + wantHost
	cookieName := CookieName(port)

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		setSecurityHeaders(w.Header())

		// 1. Host check stops DNS rebinding.
		if r.Host != wantHost {
			deny(w, http.StatusForbidden, "Forbidden")
			return
		}

		// 3. Token exchange.
		if r.Method == http.MethodGet && r.URL.Path == "/" && r.URL.Query().Has("token") {
			if !equal(r.URL.Query().Get("token"), token) {
				deny(w, http.StatusForbidden, openURLHint)
				return
			}
			// No Secure flag: the server listens on plain http at 127.0.0.1 only.
			http.SetCookie(w, &http.Cookie{ //nolint:gosec // G124: Secure would drop the cookie on http
				Name:     cookieName,
				Value:    token,
				Path:     "/",
				HttpOnly: true,
				SameSite: http.SameSiteStrictMode,
			})
			w.Header().Set("Location", "/")
			w.WriteHeader(http.StatusSeeOther)
			return
		}

		// 4. Every other request needs the cookie.
		c, err := r.Cookie(cookieName)
		if err != nil || !equal(c.Value, token) {
			deny(w, http.StatusForbidden, openURLHint)
			return
		}

		// 5. Origin and Sec-Fetch-Site for state-changing requests and upgrades.
		if (r.Method != http.MethodGet && r.Method != http.MethodHead) || isUpgrade(r) {
			if !equal(r.Header.Get("Origin"), wantOrigin) {
				deny(w, http.StatusForbidden, "Forbidden")
				return
			}
			if sfs := r.Header.Get("Sec-Fetch-Site"); sfs != "" && sfs != "same-origin" {
				deny(w, http.StatusForbidden, "Forbidden")
				return
			}
		}

		// 6. Content-Type and body limit.
		switch r.Method {
		case http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete:
			if r.ContentLength != 0 {
				mt, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
				if err != nil || mt != "application/json" {
					deny(w, http.StatusUnsupportedMediaType, "Content-Type must be application/json")
					return
				}
			}
			r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
		}

		next.ServeHTTP(w, r)
	})
}
