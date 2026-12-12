package exam

import (
	"context"
	"os"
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
	if !filepath.IsAbs(e.Dir) || e.Number != "1" || len(e.Questions) != 20 {
		t.Errorf("unexpected exam: dir=%q number=%q questions=%d", e.Dir, e.Number, len(e.Questions))
	}
	if _, err := Load(ctx, "../../..", "99"); err == nil {
		t.Error("expected error for unknown exam number")
	}
}

func TestLoadConfigRejectsEmptyProfile(t *testing.T) {
	_, err := LoadConfig(context.Background(), "testdata/noprofile")
	if err == nil || !strings.Contains(err.Error(), "MINIKUBE_PROFILE") {
		t.Fatalf("err = %v, want it to name MINIKUBE_PROFILE", err)
	}
}

func TestLoadConfigIgnoresEnvironment(t *testing.T) {
	t.Setenv("MINIKUBE_PROFILE", "leaked")
	_, err := LoadConfig(context.Background(), "testdata/noprofile")
	if err == nil || !strings.Contains(err.Error(), "MINIKUBE_PROFILE") {
		t.Fatalf("err = %v, want it to name MINIKUBE_PROFILE", err)
	}
}

func TestLoadConfigRejectsBadNumbers(t *testing.T) {
	base, err := os.ReadFile("testdata/exam.conf")
	if err != nil {
		t.Fatal(err)
	}
	tests := []struct{ key, from, to string }{
		{"EXAM_DURATION", "EXAM_DURATION=90", "EXAM_DURATION=0"},
		{"TOTAL_QUESTIONS", "TOTAL_QUESTIONS=3", "TOTAL_QUESTIONS=-1"},
		{"TOTAL_POINTS", "TOTAL_POINTS=20", "TOTAL_POINTS=0"},
		{"PASSING_PERCENTAGE", "PASSING_PERCENTAGE=70", "PASSING_PERCENTAGE=0"},
		{"PASSING_PERCENTAGE", "PASSING_PERCENTAGE=70", "PASSING_PERCENTAGE=101"},
	}
	for _, tt := range tests {
		t.Run(tt.to, func(t *testing.T) {
			dir := t.TempDir()
			conf := strings.Replace(string(base), tt.from, tt.to, 1)
			if err := os.WriteFile(filepath.Join(dir, "exam.conf"), []byte(conf), 0o600); err != nil {
				t.Fatal(err)
			}
			_, err := LoadConfig(context.Background(), dir)
			if err == nil || !strings.Contains(err.Error(), tt.key) {
				t.Fatalf("err = %v, want it to name %s", err, tt.key)
			}
		})
	}
}
