package shellenv

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"cks-dojo/ui/internal/term"
	"cks-dojo/ui/internal/testutil"
)

const markerKubectl = `if [ "$1" = config ]; then echo 'apiVersion: v1 # marker'; fi`

func envValues(env []string, key string) []string {
	var out []string
	for _, e := range env {
		if v, ok := strings.CutPrefix(e, key+"="); ok {
			out = append(out, v)
		}
	}
	return out
}

func mustPrepare(t *testing.T, dir string, required bool) Prepared {
	t.Helper()
	p, err := Prepare(context.Background(), dir, t.TempDir(), "cks-dojo", required)
	if err != nil {
		t.Fatalf("Prepare: %v", err)
	}
	return p
}

func TestKubeconfigWritten(t *testing.T) {
	argsLog := testutil.FakeKubectl(t, markerKubectl)
	dir := filepath.Join(t.TempDir(), "session")
	mustPrepare(t, dir, true)

	path := filepath.Join(dir, "kubeconfig")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(data), "marker") {
		t.Errorf("kubeconfig = %q, want marker", data)
	}
	if fi, _ := os.Stat(path); fi.Mode().Perm() != 0o600 {
		t.Errorf("kubeconfig mode = %v, want 0600", fi.Mode().Perm())
	}
	if fi, _ := os.Stat(dir); fi.Mode().Perm() != 0o700 {
		t.Errorf("session dir mode = %v, want 0700", fi.Mode().Perm())
	}
	log, _ := os.ReadFile(argsLog)
	if got := strings.TrimSpace(string(log)); got != "config view --minify --flatten --context cks-dojo" {
		t.Errorf("kubectl args = %q", got)
	}
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if strings.Contains(e.Name(), "tmp") {
			t.Errorf("temp file left behind: %s", e.Name())
		}
	}
}

func TestKubeconfigRequiredFails(t *testing.T) {
	testutil.FakeKubectl(t, "echo boom >&2; exit 1")
	_, err := Prepare(context.Background(), t.TempDir(), t.TempDir(), "cks-dojo", true)
	if err == nil || !strings.Contains(err.Error(), "cks-dojo") {
		t.Fatalf("err = %v, want error mentioning the profile", err)
	}
}

func TestKubeconfigOptional(t *testing.T) {
	testutil.FakeKubectl(t, "exit 1")
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "kubeconfig"), []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	p := mustPrepare(t, dir, false)

	if _, err := os.Stat(filepath.Join(dir, "kubeconfig")); !os.IsNotExist(err) {
		t.Errorf("old kubeconfig should be removed, stat err = %v", err)
	}
	n := 0
	for _, w := range p.Warnings {
		if strings.Contains(w, "kubeconfig") {
			n++
		}
	}
	if n != 1 {
		t.Errorf("kubeconfig warnings = %d, want 1: %v", n, p.Warnings)
	}
	got := envValues(p.Spec.Env, "KUBECONFIG")
	if len(got) != 1 || got[0] != filepath.Join(dir, "kubeconfig") {
		t.Errorf("KUBECONFIG = %v", got)
	}
}

func TestEnv(t *testing.T) {
	testutil.FakeKubectl(t, markerKubectl)
	t.Setenv("KUBECONFIG", "/global/config")
	t.Setenv("TERM", "dumb")
	t.Setenv("CKS_DOJO_EXAM", "0")
	dir := t.TempDir()
	repo := t.TempDir()
	p, err := Prepare(context.Background(), dir, repo, "cks-dojo", true)
	if err != nil {
		t.Fatal(err)
	}
	for key, want := range map[string]string{
		"KUBECONFIG":    filepath.Join(dir, "kubeconfig"),
		"TERM":          "xterm-256color",
		"CKS_DOJO_EXAM": "1",
		"PATH":          os.Getenv("PATH"),
	} {
		got := envValues(p.Spec.Env, key)
		if len(got) != 1 || got[0] != want {
			t.Errorf("%s = %v, want exactly [%s]", key, got, want)
		}
	}
	if p.Spec.Dir != repo {
		t.Errorf("Dir = %q", p.Spec.Dir)
	}
	want := []string{"--rcfile", filepath.Join(dir, "bashrc"), "-i"}
	if strings.Join(p.Spec.Args, "|") != strings.Join(want, "|") {
		t.Errorf("Args = %v, want %v", p.Spec.Args, want)
	}
}

// The exam shell keeps its own history file in the session dir.
func TestEnvHistfile(t *testing.T) {
	testutil.FakeKubectl(t, markerKubectl)
	t.Setenv("HISTFILE", "/home/someone/.bash_history")
	dir := t.TempDir()
	p := mustPrepare(t, dir, true)
	got := envValues(p.Spec.Env, "HISTFILE")
	if len(got) != 1 || got[0] != filepath.Join(dir, "bash_history") {
		t.Errorf("HISTFILE = %v, want exactly [%s]", got, filepath.Join(dir, "bash_history"))
	}
}

// Prepare tightens an existing session dir with a looser mode.
func TestSessionDirModeTightened(t *testing.T) {
	testutil.FakeKubectl(t, markerKubectl)
	dir := filepath.Join(t.TempDir(), "session")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0o755); err != nil { //nolint:gosec // G302: the looser dir mode under test
		t.Fatal(err)
	}
	mustPrepare(t, dir, true)
	if fi, _ := os.Stat(dir); fi.Mode().Perm() != 0o700 {
		t.Errorf("session dir mode = %v, want 0700", fi.Mode().Perm())
	}
}

// kubectl that exits 0 without output is a failure too.
func TestKubeconfigEmptyOutput(t *testing.T) {
	testutil.FakeKubectl(t, "exit 0")
	if _, err := Prepare(context.Background(), t.TempDir(), t.TempDir(), "cks-dojo", true); err == nil || !strings.Contains(err.Error(), "cks-dojo") {
		t.Fatalf("required: err = %v, want error mentioning the profile", err)
	}

	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "kubeconfig"), []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	p := mustPrepare(t, dir, false)
	if _, err := os.Stat(filepath.Join(dir, "kubeconfig")); !os.IsNotExist(err) {
		t.Errorf("optional: kubeconfig should not exist, stat err = %v", err)
	}
	n := 0
	for _, w := range p.Warnings {
		if strings.Contains(w, "kubeconfig") {
			n++
		}
	}
	if n != 1 {
		t.Errorf("optional: kubeconfig warnings = %d, want 1: %v", n, p.Warnings)
	}
}

func TestOldBashWarning(t *testing.T) {
	kubectlLog := testutil.FakeKubectl(t, markerKubectl)
	bashDir := t.TempDir()
	script := "#!/bin/bash\necho 'GNU bash, version 3.2.57(1)-release (arm64-apple-darwin25)'\n"
	if err := os.WriteFile(filepath.Join(bashDir, "bash"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bashDir+string(os.PathListSeparator)+filepath.Dir(kubectlLog))

	p := mustPrepare(t, t.TempDir(), true)
	if p.Spec.Path != "/bin/bash" {
		t.Errorf("Path = %q, want /bin/bash", p.Spec.Path)
	}
	found := false
	for _, w := range p.Warnings {
		if strings.Contains(w, "4.1") {
			found = true
		}
	}
	if !found {
		t.Errorf("no 4.1 warning in %v", p.Warnings)
	}
}

func TestRCFile(t *testing.T) {
	testutil.FakeKubectl(t, markerKubectl)
	dir := t.TempDir()
	mustPrepare(t, dir, true)

	path := filepath.Join(dir, "bashrc")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(path); fi.Mode().Perm() != 0o600 {
		t.Errorf("rc mode = %v, want 0600", fi.Mode().Perm())
	}
	if !strings.Contains(string(data), "alias k=kubectl") {
		t.Error("rc file has no alias")
	}
	if strings.Contains(string(data), "KUBECONFIG") {
		t.Error("rc file must not mention KUBECONFIG")
	}
	if !strings.Contains(string(data), "declare -F _get_comp_words_by_ref") {
		t.Error("rc file must load kubectl completion only with bash-completion")
	}
	if out, err := exec.Command("/bin/bash", "-n", path).CombinedOutput(); err != nil {
		t.Errorf("bash -n: %v: %s", err, out)
	}
}

func TestBashVersionOK(t *testing.T) {
	for line, want := range map[string]bool{
		"GNU bash, version 3.2.57(1)-release": false,
		"GNU bash, version 4.0.44(1)-release": false,
		"GNU bash, version 4.1.0(1)-release":  true,
		"GNU bash, version 5.2.15(1)-release": true,
		"something else":                      false,
	} {
		if got := bashVersionOK(line); got != want {
			t.Errorf("bashVersionOK(%q) = %v, want %v", line, got, want)
		}
	}
}

func TestInstallHint(t *testing.T) {
	for goos, want := range map[string]string{
		"darwin":  "brew install bash bash-completion@2",
		"linux":   "sudo apt install bash-completion",
		"freebsd": "PREREQUISITES.md",
	} {
		if got := installHint(goos); !strings.Contains(got, want) {
			t.Errorf("installHint(%q) = %q, want it to contain %q", goos, got, want)
		}
	}
	if got := installHint("linux"); !strings.Contains(got, "sudo dnf install bash-completion") {
		t.Errorf("installHint(linux) = %q, want the Fedora command too", got)
	}
}

func TestShellHasAliasAndContext(t *testing.T) {
	// The fake kubectl prints nothing for "completion" and exits 0.
	testutil.FakeKubectl(t, markerKubectl)
	if out, err := exec.Command("bash", "-c", "echo ${BASH_VERSINFO[0]}").Output(); err != nil || strings.TrimSpace(string(out)) < "4" {
		t.Skip("bash on PATH is older than 4")
	}
	dir := t.TempDir()
	p := mustPrepare(t, dir, true)

	m := term.NewManager(p.Spec, func() bool { return true })
	defer m.Shutdown()
	_, live, detach, err := m.Attach(1)
	if err != nil {
		t.Fatal(err)
	}
	defer detach()
	if err := m.Write(1, []byte("type k; echo \"$KUBECONFIG\"\n")); err != nil {
		t.Fatal(err)
	}
	var out strings.Builder
	deadline := time.After(15 * time.Second)
	for !strings.Contains(out.String(), "k is aliased to") || !strings.Contains(out.String(), dir) {
		select {
		case b := <-live:
			out.Write(b)
		case <-deadline:
			t.Fatalf("output lacks alias or session path: %q", out.String())
		}
	}
}
