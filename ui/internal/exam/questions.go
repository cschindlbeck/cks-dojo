package exam

import (
	"bytes"
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/extension"
)

// MetaRow is one row of a question's metadata table.
type MetaRow struct{ Key, Value string }

// Question is one parsed question block.
type Question struct {
	Number, Points int
	Title, Domain  string
	Meta           []MetaRow
	HTML           string // rendered body: metadata table, task, code blocks
}

var (
	headingRE = regexp.MustCompile(`^## Question (\d+) \| (.+) \| (\d+) points?\s*$`)
	// A line that matches headingStartRE but not headingRE is a malformed
	// question heading.
	headingStartRE = regexp.MustCompile(`^## Question \d`)
)

// md renders with default options: raw HTML in the source is not passed through.
var md = goldmark.New(goldmark.WithExtensions(extension.GFM))

// ParseQuestions splits questions.md into questions. Text before the first
// question is ignored.
func ParseQuestions(markdown []byte) ([]Question, error) {
	text := strings.ReplaceAll(string(markdown), "\r\n", "\n")
	var (
		qs      []Question
		body    []string
		cur     *Question
		fence   string // fence marker that opened the current code block
		flushFn = func() error {
			if cur == nil {
				return nil
			}
			err := finish(cur, body)
			if err == nil {
				qs = append(qs, *cur)
			}
			cur, body = nil, nil
			return err
		}
	)
	for i, line := range strings.Split(text, "\n") {
		if marker, ok := fenceMarker(line); ok {
			switch {
			case fence == "":
				fence = marker
			case strings.HasPrefix(marker, fence[:1]) && len(marker) >= len(fence):
				fence = ""
			}
		}
		if fence == "" {
			if m := headingRE.FindStringSubmatch(line); m != nil {
				if err := flushFn(); err != nil {
					return nil, err
				}
				n, _ := strconv.Atoi(m[1])
				p, _ := strconv.Atoi(m[3])
				cur = &Question{Number: n, Title: strings.TrimSpace(m[2]), Points: p}
				continue
			}
			if headingStartRE.MatchString(line) {
				return nil, fmt.Errorf("line %d: malformed question heading: %q", i+1, line)
			}
		}
		if cur != nil {
			body = append(body, line)
		}
	}
	if err := flushFn(); err != nil {
		return nil, err
	}
	return qs, nil
}

// fenceMarker returns the leading fence run (``` or ~~~, at least 3) of a line.
func fenceMarker(line string) (string, bool) {
	t := strings.TrimLeft(line, " ")
	if len(line)-len(t) > 3 || len(t) < 3 {
		return "", false
	}
	c := t[0]
	if c != '`' && c != '~' {
		return "", false
	}
	n := 0
	for n < len(t) && t[n] == c {
		n++
	}
	if n < 3 {
		return "", false
	}
	return t[:n], true
}

// finish strips the trailing rule, extracts the metadata and renders the body.
func finish(q *Question, body []string) error {
	for len(body) > 0 && strings.TrimSpace(body[len(body)-1]) == "" {
		body = body[:len(body)-1]
	}
	if len(body) > 0 && strings.TrimSpace(body[len(body)-1]) == "---" {
		body = body[:len(body)-1]
	}
	q.Meta = parseMeta(body)
	for _, r := range q.Meta {
		if r.Key == "CKS Domain" {
			q.Domain = r.Value
		}
	}
	var buf bytes.Buffer
	if err := md.Convert([]byte(strings.Join(body, "\n")), &buf); err != nil {
		return fmt.Errorf("question %d: render: %w", q.Number, err)
	}
	q.HTML = buf.String()
	return nil
}

// parseMeta reads the first table outside code fences. Rows look like
// `| **Key** | value |`. Header and separator rows are skipped.
func parseMeta(body []string) []MetaRow {
	var rows []MetaRow
	fence := ""
	inTable := false
	for _, line := range body {
		if marker, ok := fenceMarker(line); ok {
			if fence == "" {
				fence = marker
			} else if strings.HasPrefix(marker, fence[:1]) && len(marker) >= len(fence) {
				fence = ""
			}
			continue
		}
		if fence != "" {
			continue
		}
		t := strings.TrimSpace(line)
		if !strings.HasPrefix(t, "|") {
			if inTable {
				break
			}
			continue
		}
		inTable = true
		cells := strings.Split(strings.Trim(t, "|"), "|")
		if len(cells) < 2 {
			continue
		}
		key := strings.TrimSpace(cells[0])
		if !strings.HasPrefix(key, "**") || !strings.HasSuffix(key, "**") || len(key) < 5 {
			continue
		}
		rows = append(rows, MetaRow{
			Key:   strings.TrimSpace(key[2 : len(key)-2]),
			Value: strings.TrimSpace(strings.Join(cells[1:], "|")),
		})
	}
	return rows
}

// Validate checks numbering, totals and the Points table rows.
func Validate(cfg Config, qs []Question) error {
	sum := 0
	for i, q := range qs {
		if q.Number != i+1 {
			return fmt.Errorf("question numbers have a gap or are out of order: position %d has number %d, want %d", i+1, q.Number, i+1)
		}
		sum += q.Points
		for _, r := range q.Meta {
			if r.Key == "Points" && r.Value != strconv.Itoa(q.Points) {
				return fmt.Errorf("question %d: Points row is %q but heading says %d", q.Number, r.Value, q.Points)
			}
		}
	}
	if len(qs) != cfg.TotalQuestions {
		return fmt.Errorf("found %d questions, TOTAL_QUESTIONS is %d", len(qs), cfg.TotalQuestions)
	}
	if sum != cfg.TotalPoints {
		return fmt.Errorf("heading points add up to %d, TOTAL_POINTS is %d", sum, cfg.TotalPoints)
	}
	return nil
}
