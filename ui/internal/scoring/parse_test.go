package scoring

import (
	"os"
	"strings"
	"testing"
)

func checkOK(t *testing.T, res Result) {
	t.Helper()
	if !res.OK || res.Failure != "" || res.Log != "" {
		t.Fatalf("want OK result, got %+v", res)
	}
	if res.Total != 13 || res.Max != 22 || res.Threshold != 12 || !res.Passed {
		t.Errorf("verdict: got total=%d max=%d threshold=%d passed=%v", res.Total, res.Max, res.Threshold, res.Passed)
	}
	want := []struct {
		num   int
		title string
		score int
		max   int
		crit  []Criterion
	}{
		{1, "Audit Logging", 3, 8, []Criterion{{true, "Local file exists"}, {false, "Policy on node"}, {true, "Flag set"}}},
		{2, "NetworkPolicy Default Deny", 10, 10, []Criterion{{true, "Deny policy exists"}}},
		{3, "RBAC | Least Privilege", 0, 4, []Criterion{{false, "Role is narrow"}}},
	}
	if len(res.Questions) != len(want) {
		t.Fatalf("got %d questions, want %d", len(res.Questions), len(want))
	}
	for i, w := range want {
		q := res.Questions[i]
		if q.Number != w.num || q.Title != w.title || q.Score != w.score || q.Max != w.max {
			t.Errorf("question %d: got %+v", i, q)
		}
		if len(q.Criteria) != len(w.crit) {
			t.Fatalf("question %d: got %d criteria, want %d", i, len(q.Criteria), len(w.crit))
		}
		for j, c := range w.crit {
			if q.Criteria[j] != c {
				t.Errorf("question %d criterion %d: got %+v, want %+v", i, j, q.Criteria[j], c)
			}
		}
	}
}

func parseFile(t *testing.T, name string) (Result, error) {
	t.Helper()
	data, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return Parse(data)
}

func TestParseOK(t *testing.T) {
	res, err := parseFile(t, "ok.log")
	if err != nil {
		t.Fatal(err)
	}
	checkOK(t, res)
}

func TestParseNoisy(t *testing.T) {
	res, err := parseFile(t, "noisy.log")
	if err != nil {
		t.Fatal(err)
	}
	checkOK(t, res)
}

func TestParseNoTotal(t *testing.T) {
	data, err := os.ReadFile("testdata/ok.log")
	if err != nil {
		t.Fatal(err)
	}
	cut := data[:strings.Index(string(data), "TOTAL")]
	if _, err := Parse(cut); err == nil {
		t.Fatal("want error for output without TOTAL line")
	}
}

func TestParseFail(t *testing.T) {
	res, err := Parse([]byte("TOTAL: 10 / 92 -- FAIL (threshold: 61)\n"))
	if err != nil {
		t.Fatal(err)
	}
	if res.Passed || res.Threshold != 61 || res.Total != 10 || res.Max != 92 || !res.OK {
		t.Errorf("got %+v", res)
	}
}

func TestParseWarning(t *testing.T) {
	out := "\x1b[0;33mQuestion 1 | A (5 points)\x1b[0m\n  [FAIL] x\n  Question 1 score: 0 / 5\n\n" +
		"SCORING WARNING: kube-apiserver restarted during scoring.\r\n" +
		"TOTAL: 0 / 5 -- FAIL (threshold: 4)\n"
	res, err := Parse([]byte(out))
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Warnings) != 1 || res.Warnings[0] != "kube-apiserver restarted during scoring." {
		t.Errorf("Warnings = %q", res.Warnings)
	}

	ok, err := parseFile(t, "ok.log")
	if err != nil {
		t.Fatal(err)
	}
	if ok.Warnings != nil {
		t.Errorf("Warnings without warning lines = %q, want nil", ok.Warnings)
	}
}
