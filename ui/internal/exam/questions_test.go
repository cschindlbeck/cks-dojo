package exam

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"testing"
)

func TestParseRealExam(t *testing.T) {
	data, err := os.ReadFile("../../../exams/cks-simulation1/questions.md")
	if err != nil {
		t.Fatal(err)
	}
	qs, err := ParseQuestions(data)
	if err != nil {
		t.Fatal(err)
	}
	if len(qs) != 20 {
		t.Fatalf("got %d questions, want 20", len(qs))
	}
	sum := 0
	for i, q := range qs {
		if q.Number != i+1 {
			t.Errorf("question %d has number %d", i, q.Number)
		}
		sum += q.Points
		if strings.Contains(q.HTML, "<hr") {
			t.Errorf("question %d HTML contains <hr", q.Number)
		}
	}
	if sum != 153 {
		t.Errorf("points sum = %d, want 153", sum)
	}
	q := qs[0]
	if q.Title != "Audit Logging" || q.Points != 8 || q.Domain != "Cluster Setup" {
		t.Errorf("unexpected first question: %q %d %q", q.Title, q.Points, q.Domain)
	}
	if got := qs[10].Domain; got != "Monitoring, Logging and Runtime Security" {
		t.Errorf("question 11 domain = %q", got)
	}
	checkDomainWeights(t, qs)
	if !strings.Contains(q.HTML, "<table>") {
		t.Error("HTML lacks <table>")
	}
	if !strings.Contains(q.HTML, "<code>./exam/course/1/audit-policy.yaml</code>") {
		t.Error("HTML lacks file path code span")
	}
}

// checkDomainWeights checks that the points per domain follow the CKS
// curriculum v1.37 weights, within two percentage points.
func checkDomainWeights(t *testing.T, qs []Question) {
	t.Helper()
	weights := map[string]float64{
		"Cluster Setup":                            15,
		"Cluster Hardening":                        15,
		"System Hardening":                         10,
		"Minimize Microservice Vulnerabilities":    20,
		"Supply Chain Security":                    20,
		"Monitoring, Logging and Runtime Security": 20,
	}
	sum := 0
	perDomain := map[string]int{}
	for _, q := range qs {
		if _, ok := weights[q.Domain]; !ok {
			t.Errorf("question %d has unknown domain %q", q.Number, q.Domain)
		}
		perDomain[q.Domain] += q.Points
		sum += q.Points
	}
	for d, w := range weights {
		got := float64(perDomain[d]) * 100 / float64(sum)
		if got < w-2 || got > w+2 {
			t.Errorf("domain %q has %.1f%% of the points, want %.0f%%", d, got, w)
		}
	}
}

// drillRE matches the exam.conf line that marks a short drill. A drill has
// fewer questions and does not follow the CKS domain weights.
var drillRE = regexp.MustCompile(`(?m)^EXAM_KIND="?drill"?[ \t]*$`)

// TestLoadAllExams loads every exam in the repo like the exam UI does.
func TestLoadAllExams(t *testing.T) {
	repoRoot, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	dirs, err := filepath.Glob(filepath.Join(repoRoot, "exams", "cks-simulation*"))
	if err != nil {
		t.Fatal(err)
	}
	if len(dirs) < 2 {
		t.Fatalf("found %d exams, want at least 2", len(dirs))
	}
	for _, dir := range dirs {
		num := strings.TrimPrefix(filepath.Base(dir), "cks-simulation")
		t.Run(num, func(t *testing.T) {
			ex, err := Load(context.Background(), repoRoot, num)
			if err != nil {
				t.Fatal(err)
			}
			conf, err := os.ReadFile(filepath.Join(dir, "exam.conf"))
			if err != nil {
				t.Fatal(err)
			}
			if drillRE.Match(conf) {
				return
			}
			if len(ex.Questions) != 20 {
				t.Errorf("got %d questions, want 20", len(ex.Questions))
			}
			checkDomainWeights(t, ex.Questions)
		})
	}
}

func TestParseHeadingInCodeFence(t *testing.T) {
	md := "## Question 1 | A | 2 points\n\n```\n## Question 9 | X | 1 points\n```\n\n~~~\n## Question 8 | Y | 1 points\n~~~\n"
	qs, err := ParseQuestions([]byte(md))
	if err != nil {
		t.Fatal(err)
	}
	if len(qs) != 1 || qs[0].Number != 1 {
		t.Fatalf("got %+v", qs)
	}
}

func TestParseMissingTable(t *testing.T) {
	qs, err := ParseQuestions([]byte("## Question 1 | A | 2 points\n\nJust text.\n"))
	if err != nil {
		t.Fatal(err)
	}
	if len(qs) != 1 || qs[0].Domain != "" || qs[0].Meta != nil {
		t.Fatalf("got %+v", qs)
	}
}

func TestParseCRLFAndTrailingSpaces(t *testing.T) {
	lf := "# T\n\npre\n\n## Question 1 | A | 2 points\n\n| | |\n| --- | --- |\n| **Points** | 2 |\n| **CKS Domain** | Dom |\n\ntext\n\n---\n\n## Question 2 | B | 3 points\n\nbody\n"
	crlf := strings.ReplaceAll(lf, "\n", "\r\n")
	crlf = strings.Replace(crlf, "2 points\r\n", "2 points   \r\n", 1)
	a, err := ParseQuestions([]byte(lf))
	if err != nil {
		t.Fatal(err)
	}
	b, err := ParseQuestions([]byte(crlf))
	if err != nil {
		t.Fatal(err)
	}
	if len(a) != 2 || !reflect.DeepEqual(a, b) {
		t.Fatalf("LF %+v\nCRLF %+v", a, b)
	}
	if a[0].Domain != "Dom" {
		t.Errorf("domain = %q", a[0].Domain)
	}
}

func TestParseRawHTMLNotRendered(t *testing.T) {
	qs, err := ParseQuestions([]byte("## Question 1 | A | 1 point\n\n<script>alert(1)</script>\n"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(qs[0].HTML, "<script") {
		t.Errorf("raw HTML passed through: %s", qs[0].HTML)
	}
}

func TestParseSingularPoint(t *testing.T) {
	qs, err := ParseQuestions([]byte("## Question 1 | A | 1 point\n\nx\n"))
	if err != nil {
		t.Fatal(err)
	}
	if len(qs) != 1 || qs[0].Points != 1 {
		t.Fatalf("got %+v", qs)
	}
}

func TestValidate(t *testing.T) {
	q := func(n, p int) Question { return Question{Number: n, Points: p} }
	cfg := Config{TotalQuestions: 3, TotalPoints: 6}
	tests := []struct {
		name    string
		cfg     Config
		qs      []Question
		wantErr string // empty means no error
	}{
		{"ok", cfg, []Question{q(1, 1), q(2, 2), q(3, 3)}, ""},
		{"gap", cfg, []Question{q(1, 1), q(2, 2), q(4, 3)}, "position 3 has number 4, want 3"},
		{"count", Config{TotalQuestions: 4, TotalPoints: 6}, []Question{q(1, 1), q(2, 2), q(3, 3)}, "found 3 questions, TOTAL_QUESTIONS is 4"},
		{"points sum", Config{TotalQuestions: 3, TotalPoints: 10}, []Question{q(1, 1), q(2, 2), q(3, 3)}, "add up to 6, TOTAL_POINTS is 10"},
		{"table points", cfg, []Question{q(1, 1), {Number: 2, Points: 2, Meta: []MetaRow{{"Points", "5"}}}, q(3, 3)}, "question 2: Points row is \"5\" but heading says 2"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := Validate(tt.cfg, tt.qs)
			if tt.wantErr == "" {
				if err != nil {
					t.Fatal(err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("err = %v, want it to contain %q", err, tt.wantErr)
			}
		})
	}
}

func TestParseMalformedHeading(t *testing.T) {
	md := "## Question 1 | A | 2 points\n\nok\n\n## Question 5 | Title | 5 pts\n"
	_, err := ParseQuestions([]byte(md))
	if err == nil || !strings.Contains(err.Error(), "line 5") || !strings.Contains(err.Error(), "## Question 5 | Title | 5 pts") {
		t.Fatalf("err = %v", err)
	}
	// Other headings and fenced lines stay body text.
	ok := "## Question 1 | A | 2 points\n\n## Other\n\n```\n## Question 5 | Title | 5 pts\n```\n"
	if _, err := ParseQuestions([]byte(ok)); err != nil {
		t.Fatal(err)
	}
}

// Only a line that starts like a question heading with a number is a
// malformed heading. Headings such as "## Questions overview" are body text.
func TestParseQuestionLikeHeadings(t *testing.T) {
	for _, line := range []string{"## Questions overview", "## Question notes", "## Question"} {
		md := "## Question 1 | A | 2 points\n\n" + line + "\n\nmore\n"
		qs, err := ParseQuestions([]byte(md))
		if err != nil {
			t.Errorf("%q: %v", line, err)
			continue
		}
		if len(qs) != 1 || !strings.Contains(qs[0].HTML, strings.TrimPrefix(line, "## ")) {
			t.Errorf("%q: questions %+v, want one question with the line in its body", line, qs)
		}
	}
	for _, line := range []string{"## Question 2", "## Question 2 | B", "## Question 2 | B | x points", "## Question 12: B"} {
		md := "## Question 1 | A | 2 points\n\n" + line + "\n"
		if _, err := ParseQuestions([]byte(md)); err == nil || !strings.Contains(err.Error(), "malformed question heading") {
			t.Errorf("%q: err = %v, want a malformed heading error", line, err)
		}
	}
}
