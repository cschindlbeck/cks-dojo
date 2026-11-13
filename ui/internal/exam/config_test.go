package exam

import (
	"context"
	"path/filepath"
	"strings"
	"testing"
)

func TestLoadConfig(t *testing.T) {
	ctx := context.Background()

	t.Run("fixture", func(t *testing.T) {
		cfg, err := LoadConfig(ctx, "testdata")
		if err != nil {
			t.Fatal(err)
		}
		want := Config{
			Name:              "Fixture Exam",
			ID:                "fixture1",
			DurationMinutes:   90,
			TotalQuestions:    3,
			TotalPoints:       20,
			PassingPercentage: 70,
			MinikubeProfile:   "fixture-profile",
			QuestionsFile:     "q.md",
			LocalPathPrefix:   "exam/fixture",
		}
		if cfg != want {
			t.Fatalf("got %+v, want %+v", cfg, want)
		}
	})

	t.Run("missing file", func(t *testing.T) {
		dir := t.TempDir()
		_, err := LoadConfig(ctx, dir)
		if err == nil {
			t.Fatal("expected error")
		}
		if !strings.Contains(err.Error(), filepath.Join(dir, "exam.conf")) {
			t.Fatalf("error does not contain path: %v", err)
		}
	})
}

func TestLoadRealExam(t *testing.T) {
	ctx := context.Background()
	e, err := Load(ctx, "../../..", "1")
	if err != nil {
		t.Fatal(err)
	}
	if e.Config.MinikubeProfile != "cks-dojo" {
		t.Errorf("profile = %q", e.Config.MinikubeProfile)
	}
	if e.Config.DurationMinutes != 120 {
		t.Errorf("duration = %d", e.Config.DurationMinutes)
	}
	if !filepath.IsAbs(e.Dir) || e.Number != "1" || len(e.Questions) != 11 {
		t.Errorf("unexpected exam: dir=%q number=%q questions=%d", e.Dir, e.Number, len(e.Questions))
	}
	if _, err := Load(ctx, "../../..", "99"); err == nil {
		t.Error("expected error for unknown exam number")
	}
}
