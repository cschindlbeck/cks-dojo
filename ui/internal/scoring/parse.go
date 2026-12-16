// Package scoring runs an exam's run-scoring.sh and parses its text output.
package scoring

import (
	"errors"
	"regexp"
	"strconv"
	"strings"
)

// Criterion is one [PASS] or [FAIL] line.
type Criterion struct {
	Passed bool   `json:"passed"`
	Text   string `json:"text"`
}

// QuestionResult is the scored block of one question.
type QuestionResult struct {
	Number   int         `json:"number"`
	Title    string      `json:"title"`
	Score    int         `json:"score"`
	Max      int         `json:"max"`
	Criteria []Criterion `json:"criteria"`
}

// Result is the outcome of a scoring run. Failures have OK == false.
type Result struct {
	OK        bool   `json:"ok"`
	Failure   string `json:"failure,omitempty"`
	Total     int    `json:"total"`
	Max       int    `json:"max"`
	Threshold int    `json:"threshold"`
	Passed    bool   `json:"passed"`
	// Warnings are the SCORING WARNING lines, for example a kube-apiserver
	// restart during the scoring.
	Warnings  []string         `json:"warnings,omitempty"`
	Questions []QuestionResult `json:"questions"`
	Log       string           `json:"log,omitempty"`
}

var (
	ansiRe      = regexp.MustCompile(`\x1b\[[0-9;?]*[ -/]*[@-~]`)
	headerRe    = regexp.MustCompile(`^Question (\d+) \| (.+) \((\d+) points?\)$`)
	criterionRe = regexp.MustCompile(`^\[(PASS|FAIL)\] (.*)$`)
	scoreRe     = regexp.MustCompile(`^Question (\d+) score: (\d+) / (\d+)$`)
	warningRe   = regexp.MustCompile(`^SCORING WARNING: (.+)$`)
	totalRe     = regexp.MustCompile(`^TOTAL: (\d+) / (\d+) -- (PASS|FAIL) \(threshold: (\d+)\)$`)
)

// Parse strips ANSI sequences and '\r', then reads the output contract of
// run-scoring.sh. It returns an error when no TOTAL line exists.
func Parse(output []byte) (Result, error) {
	text := ansiRe.ReplaceAllString(string(output), "")
	text = strings.ReplaceAll(text, "\r", "")

	var res Result
	var cur *QuestionResult
	found := false
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(raw)
		if m := headerRe.FindStringSubmatch(line); m != nil {
			n, _ := strconv.Atoi(m[1])
			pts, _ := strconv.Atoi(m[3])
			res.Questions = append(res.Questions, QuestionResult{Number: n, Title: m[2], Max: pts, Criteria: []Criterion{}})
			cur = &res.Questions[len(res.Questions)-1]
		} else if m := criterionRe.FindStringSubmatch(line); m != nil && cur != nil {
			cur.Criteria = append(cur.Criteria, Criterion{Passed: m[1] == "PASS", Text: m[2]})
		} else if m := scoreRe.FindStringSubmatch(line); m != nil && cur != nil {
			n, _ := strconv.Atoi(m[1])
			if n == cur.Number {
				cur.Score, _ = strconv.Atoi(m[2])
				cur.Max, _ = strconv.Atoi(m[3])
			}
		} else if m := warningRe.FindStringSubmatch(line); m != nil {
			res.Warnings = append(res.Warnings, m[1])
		} else if m := totalRe.FindStringSubmatch(line); m != nil {
			res.Total, _ = strconv.Atoi(m[1])
			res.Max, _ = strconv.Atoi(m[2])
			res.Passed = m[3] == "PASS"
			res.Threshold, _ = strconv.Atoi(m[4])
			found = true
		}
	}
	if !found {
		return Result{}, errors.New("scoring output has no TOTAL line")
	}
	if res.Questions == nil {
		res.Questions = []QuestionResult{}
	}
	res.OK = true
	return res, nil
}
