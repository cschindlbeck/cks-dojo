package web

import (
	"io/fs"
	"path"
	"regexp"
	"strings"
	"testing"
)

var (
	// src and href attributes of index.html.
	htmlRefRe = regexp.MustCompile(`\b(?:src|href)\s*=\s*"([^"]*)"`)
	// Static imports, re-exports and dynamic imports of a JS module.
	importRe = regexp.MustCompile(`(?:\bfrom|\bimport)\s*\(?\s*["']([^"']+)["']`)
	// Absolute /static/ URLs in a JS module, for example a fetched asset.
	staticRe = regexp.MustCompile("[\"'`](/static/[^\"'`]+)[\"'`]")
)

func read(t *testing.T, name string) string {
	t.Helper()
	raw, err := fs.ReadFile(FS, name)
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	return string(raw)
}

// staticFile maps a /static/ URL to its name in FS, or "" for other URLs.
func staticFile(url string) string {
	name, ok := strings.CutPrefix(url, "/static/")
	if !ok {
		return ""
	}
	return name
}

func exists(name string) bool {
	st, err := fs.Stat(FS, name)
	return err == nil && !st.IsDir()
}

// ownModules lists the JS modules of the UI, without vendored files.
func ownModules(t *testing.T) []string {
	t.Helper()
	names, err := fs.Glob(FS, "js/*.js")
	if err != nil {
		t.Fatal(err)
	}
	if len(names) == 0 {
		t.Fatal("no JS modules embedded")
	}
	return names
}

// TestIndexReferencesExist guards against a broken asset path, which only a
// browser would show otherwise.
func TestIndexReferencesExist(t *testing.T) {
	html := read(t, "index.html")
	refs := htmlRefRe.FindAllStringSubmatch(html, -1)
	if len(refs) == 0 {
		t.Fatal("index.html references no assets")
	}
	for _, m := range refs {
		name := staticFile(m[1])
		if name == "" {
			t.Errorf("index.html: %q is not a /static/ URL", m[1])
			continue
		}
		if !exists(name) {
			t.Errorf("index.html: %q has no embedded file %q", m[1], name)
		}
	}
	for _, want := range []string{"vendor/xterm/xterm.js", "vendor/xterm/addon-fit.js", "vendor/xterm/xterm.css", "app.css", "js/main.js"} {
		if !strings.Contains(html, `"/static/`+want+`"`) {
			t.Errorf("index.html does not load /static/%s", want)
		}
	}
}

// TestModuleReferencesExist checks every relative import and every /static/
// URL in the UI's own JS modules.
func TestModuleReferencesExist(t *testing.T) {
	for _, name := range ownModules(t) {
		src := read(t, name)
		for _, m := range importRe.FindAllStringSubmatch(src, -1) {
			spec := m[1]
			if !strings.HasPrefix(spec, "./") && !strings.HasPrefix(spec, "../") {
				t.Errorf("%s: import %q is not relative (no import maps)", name, spec)
				continue
			}
			target := path.Join(path.Dir(name), spec)
			if !exists(target) {
				t.Errorf("%s: import %q has no embedded file %q", name, spec, target)
			}
		}
		for _, m := range staticRe.FindAllStringSubmatch(src, -1) {
			if !exists(staticFile(m[1])) {
				t.Errorf("%s: %q has no embedded file", name, m[1])
			}
		}
	}
}

// TestNoTestFilesEmbedded keeps the JS tests (ui/web/jstest) out of the
// binary.
func TestNoTestFilesEmbedded(t *testing.T) {
	err := fs.WalkDir(FS, ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if strings.HasSuffix(name, ".test.js") || name == "jstest" {
			t.Errorf("test file embedded: %s", name)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// TestNoInlineCodeOrExternalURLs keeps the page within the CSP: no inline
// script, no inline event handler, no style attribute, nothing loaded from
// another host.
func TestNoInlineCodeOrExternalURLs(t *testing.T) {
	html := read(t, "index.html")
	for _, m := range regexp.MustCompile(`<script\b[^>]*>`).FindAllString(html, -1) {
		if !strings.Contains(m, ` src="`) {
			t.Errorf("index.html: inline script %s", m)
		}
	}
	for _, bad := range []*regexp.Regexp{
		regexp.MustCompile(`\son[a-z]+\s*=`),
		regexp.MustCompile(`\sstyle\s*=`),
	} {
		if m := bad.FindString(html); m != "" {
			t.Errorf("index.html: inline attribute %q", m)
		}
	}
	files := append([]string{"index.html", "app.css"}, ownModules(t)...)
	for _, name := range files {
		src := read(t, name)
		for _, bad := range []string{"http://", "https://", "eval("} {
			if strings.Contains(src, bad) {
				t.Errorf("%s contains %q", name, bad)
			}
		}
	}
}
