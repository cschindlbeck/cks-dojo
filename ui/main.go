// Command cks-dojo-ui serves the browser exam UI of cks-dojo.
//
//	cks-dojo-ui serve  --repo-root <dir> --exam <n> [--strict] [--new] [--port <p>] [--no-open] [--duration <minutes>]
//	cks-dojo-ui status --repo-root <dir>
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
)

const usageText = `usage:
  cks-dojo-ui serve  --repo-root <dir> --exam <n> [--strict] [--new] [--port <p>] [--no-open] [--duration <minutes>]
  cks-dojo-ui status --repo-root <dir>
`

// examNumberRe limits --exam to digits, because the number becomes part of
// a path.
var examNumberRe = regexp.MustCompile(`^[0-9]+$`)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

// run executes one subcommand and returns the exit code: 0 for success and
// after a signal-driven stop, 1 for runtime errors, 2 for usage errors.
func run(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		return usageError(stderr, errors.New("no command"))
	}
	switch args[0] {
	case "serve":
		o, err := parseServe(args[1:])
		if errors.Is(err, flag.ErrHelp) {
			_, _ = fmt.Fprint(stdout, usageText)
			return 0
		}
		if err != nil {
			return usageError(stderr, err)
		}
		return serve(o, stdout, stderr)
	case "status":
		root, err := parseStatus(args[1:])
		if errors.Is(err, flag.ErrHelp) {
			_, _ = fmt.Fprint(stdout, usageText)
			return 0
		}
		if err != nil {
			return usageError(stderr, err)
		}
		return status(root, stdout)
	}
	return usageError(stderr, fmt.Errorf("unknown command %q", args[0]))
}

func usageError(stderr io.Writer, err error) int {
	_, _ = fmt.Fprintf(stderr, "cks-dojo-ui: %v\n%s", err, usageText)
	return 2
}

func newFlagSet(name string) *flag.FlagSet {
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(io.Discard) // run prints the error and the usage text
	return fs
}

func parseServe(args []string) (serveOptions, error) {
	var o serveOptions
	fs := newFlagSet("serve")
	fs.StringVar(&o.repoRoot, "repo-root", "", "cks-dojo repository root")
	fs.StringVar(&o.exam, "exam", "", "exam number")
	fs.BoolVar(&o.strict, "strict", false, "strict mode (new session only)")
	fs.BoolVar(&o.forceNew, "new", false, "discard an existing session")
	fs.IntVar(&o.port, "port", 0, "listener port on 127.0.0.1, 0 for a free port")
	fs.BoolVar(&o.noOpen, "no-open", false, "do not open a browser")
	fs.IntVar(&o.duration, "duration", 0, "exam duration in minutes (new session only)")
	if err := fs.Parse(args); err != nil {
		return o, err
	}
	durationSet := false
	fs.Visit(func(f *flag.Flag) { durationSet = durationSet || f.Name == "duration" })
	switch {
	case fs.NArg() > 0:
		return o, fmt.Errorf("unexpected argument %q", fs.Arg(0))
	case !examNumberRe.MatchString(o.exam):
		return o, fmt.Errorf("--exam must be a number, got %q", o.exam)
	case durationSet && o.duration <= 0:
		return o, fmt.Errorf("--duration must be above 0 minutes, got %d", o.duration)
	case o.port < 0 || o.port > 65535:
		return o, fmt.Errorf("--port must be 0..65535, got %d", o.port)
	}
	root, err := absRepoRoot(o.repoRoot)
	if err != nil {
		return o, err
	}
	o.repoRoot = root
	return o, nil
}

func parseStatus(args []string) (string, error) {
	var root string
	fs := newFlagSet("status")
	fs.StringVar(&root, "repo-root", "", "cks-dojo repository root")
	if err := fs.Parse(args); err != nil {
		return "", err
	}
	if fs.NArg() > 0 {
		return "", fmt.Errorf("unexpected argument %q", fs.Arg(0))
	}
	return absRepoRoot(root)
}

func absRepoRoot(root string) (string, error) {
	if root == "" {
		return "", errors.New("--repo-root is required")
	}
	return filepath.Abs(root)
}
