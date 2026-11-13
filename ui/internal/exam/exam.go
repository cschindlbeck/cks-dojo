package exam

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
)

// Exam is a loaded and validated exam.
type Exam struct {
	Number, Dir string // "1", absolute path of exams/cks-simulation1
	Config      Config
	Questions   []Question
}

// Load reads <repoRoot>/exams/cks-simulation<number>/ and validates it.
func Load(ctx context.Context, repoRoot, number string) (*Exam, error) {
	dir, err := filepath.Abs(filepath.Join(repoRoot, "exams", "cks-simulation"+number))
	if err != nil {
		return nil, err
	}
	if st, err := os.Stat(dir); err != nil || !st.IsDir() {
		return nil, fmt.Errorf("exam %q not found: %s", number, dir)
	}
	cfg, err := LoadConfig(ctx, dir)
	if err != nil {
		return nil, err
	}
	qfile := filepath.Join(dir, cfg.QuestionsFile)
	data, err := os.ReadFile(qfile)
	if err != nil {
		return nil, fmt.Errorf("read questions: %w", err)
	}
	qs, err := ParseQuestions(data)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", qfile, err)
	}
	if err := Validate(cfg, qs); err != nil {
		return nil, fmt.Errorf("%s: %w", qfile, err)
	}
	return &Exam{Number: number, Dir: dir, Config: cfg, Questions: qs}, nil
}
