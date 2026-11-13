package exam

import (
	"bytes"
	"context"
	"fmt"
	"os/exec"
	"path/filepath"
	"strconv"
)

// Config holds the scalar keys of an exam.conf.
type Config struct {
	Name, ID                       string
	DurationMinutes                int
	TotalQuestions, TotalPoints    int
	PassingPercentage              int
	MinikubeProfile                string
	QuestionsFile, LocalPathPrefix string
}

// printScript sources the config and prints the scalar keys, NUL separated.
// The order matches the field order in LoadConfig.
const printScript = `source "$1" && printf '%s\0' ` +
	`"$EXAM_NAME" "$EXAM_ID" "$EXAM_DURATION" "$TOTAL_QUESTIONS" "$TOTAL_POINTS" ` +
	`"$PASSING_PERCENTAGE" "$MINIKUBE_PROFILE" "$QUESTIONS_FILE" "$LOCAL_PATH_PREFIX"`

// LoadConfig sources <examDir>/exam.conf with bash and reads the scalar keys.
// The binary does not parse bash syntax itself.
func LoadConfig(ctx context.Context, examDir string) (Config, error) {
	path := filepath.Join(examDir, "exam.conf")
	cmd := exec.CommandContext(ctx, "bash", "-c", printScript, "bash", path)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return Config{}, fmt.Errorf("read %s: %w: %s", path, err, bytes.TrimSpace(stderr.Bytes()))
	}
	fields := bytes.Split(bytes.TrimSuffix(stdout.Bytes(), []byte{0}), []byte{0})
	if len(fields) != 9 {
		return Config{}, fmt.Errorf("read %s: got %d keys, want 9", path, len(fields))
	}
	f := make([]string, len(fields))
	for i, b := range fields {
		f[i] = string(b)
	}
	cfg := Config{
		Name:            f[0],
		ID:              f[1],
		MinikubeProfile: f[6],
		QuestionsFile:   f[7],
		LocalPathPrefix: f[8],
	}
	ints := []struct {
		key string
		val string
		dst *int
	}{
		{"EXAM_DURATION", f[2], &cfg.DurationMinutes},
		{"TOTAL_QUESTIONS", f[3], &cfg.TotalQuestions},
		{"TOTAL_POINTS", f[4], &cfg.TotalPoints},
		{"PASSING_PERCENTAGE", f[5], &cfg.PassingPercentage},
	}
	for _, in := range ints {
		n, err := strconv.Atoi(in.val)
		if err != nil {
			return Config{}, fmt.Errorf("%s: %s=%q is not a number", path, in.key, in.val)
		}
		*in.dst = n
	}
	return cfg, nil
}
