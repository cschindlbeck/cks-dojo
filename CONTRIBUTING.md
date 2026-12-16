# Contributing

## Repository layout

- `exams/cks-simulation<n>/` - one directory per exam: `exam.conf`,
  `questions.md`, `solutions.md`, `setup.sh`, `scoring-functions.sh`,
  `run-scoring.sh`, and seed files in `manifests/` and `templates/`.
- `cks-dojo.sh` - the menu and the command line entry point.
- `scripts/lib/common.sh` - shared output and check helpers of the scoring.
- `scripts/lib/falco.sh` - removes the Falco of other exams during setup.
- `scripts/e2e.sh` - the end-to-end check of one exam.
- `ui/` - source of the exam UI: a Go server with the embedded frontend in
  `ui/web/`. The build output goes to `bin/` (git-ignored).

The points per CKS domain of every exam follow the weights of the CKS
curriculum (https://github.com/cncf/curriculum).
`ui/internal/exam/questions_test.go` checks this within 2 percentage points.

## Development

| Command      | What it does                                                          |
| ------------ | --------------------------------------------------------------------- |
| `make lint`  | shellcheck, shfmt, golangci-lint and Biome (check only, CI runs it)   |
| `make test`  | Go tests with the race detector, and the JS logic tests               |
| `make build` | Builds `bin/cks-dojo-ui`                                              |
| `make fmt`   | Rewrites shell, Go and JS files in place                              |

`scripts/e2e.sh <n>` checks one exam end to end on the `cks-dojo` cluster:
`recreate` (or `setup --reset` with `--keep-cluster`), scoring of the unsolved
exam, and a start of the exam UI server. It deletes the answer files in
`exam/course/` and discards the exam session. The workflow
`.github/workflows/e2e-linux.yml` runs it for every exam on Ubuntu 24.04. It is
expensive, so it runs only after CI passed for a push to `main`, or on demand
(`gh workflow run e2e-linux.yml`).

Tools: Go (see `ui/go.mod`), `shellcheck`, `shfmt`, `golangci-lint` v2.15.0, and
Node for `npx` Biome. The JS tests need Node 22.7 or later.

The frontend has no build step and uses no CDN. xterm.js is vendored through
`scripts/vendor-xterm.sh`. Versions and checksums are in
`ui/web/vendor/xterm/VERSIONS`.

## Manual checks

`make test` covers the question parser, the session state and clock, the end
flow, scoring, and the token, Host and Origin checks. The steps below cover
what needs a real browser, a real terminal and the running `cks-dojo` cluster.
Run them after a change to the UI or to `cks-dojo.sh`.

1. **Start.** Run `./cks-dojo.sh`, option 1, practice mode. Setup runs, the
   browser opens, and the terminal shows the URL, the mode and the remaining
   time.
2. **Questions.** The metadata table and the code blocks render. Previous,
   Next and the task dropdown work. Flag a question: the dropdown shows the
   flag, the visited marks and the current question.
3. **Exam shell.** `pwd` shows the repo root. `k config get-contexts` shows
   only `cks-dojo`. `k get po<Tab>` completes (needs bash-completion v2).
   `vim` opens and closes cleanly. `+` opens a second terminal with its own
   shell.
4. **Copy and paste.** Ctrl+Shift+C copies a selection, Ctrl+Shift+V pastes.
5. **Restore.** After `vim` ran, open the same URL in a new tab. The question,
   flags, timer and terminals are the same, the scrollback shows once, and the
   prompt has no stray characters.
6. **Pause.** Pause hides the questions and the terminal. Resume shows them
   again, and the clock did not move.
7. **End.** "End exam" names the flagged and the never visited questions.
   After confirmation, the result shows points per question and PASS or FAIL.
8. **Stop and resume.** Ctrl-C in the server terminal prints "Session
   stopped." Start again with `./cks-dojo.sh 1 exam`: a practice clock did not
   move while the server was stopped.
9. **Strict mode.** `./cks-dojo.sh 1 exam --new --strict --duration 3`. There
   is no Pause button. Stop the server for a minute and start it again with
   `./cks-dojo.sh 1 exam`: the clock ran on. At zero
   the exam ends by itself and shows "Exam submitted". Terminal input is
   blocked until "Show result".
10. **Lost connection.** With the page open, stop the server. The top bar
    shows "Connection to the exam server lost" and the timer stops. After a
    new start, open the new URL (the token changes at each start).
11. **Cluster down.** `minikube stop -p cks-dojo`, then end an exam: the
    result is "Scoring failed: cluster not reachable". Start the cluster and
    click "Retry scoring".
12. **Second start.** With a server running, choose option 1 in a second
    terminal: it shows the PID of the running server and runs no setup.
13. **Your kubeconfig.** In a normal terminal, `kubectl config
    current-context` is the same as before the exam.

Steps 4 and 10, and a browser run on Linux, have not been checked yet. On
Linux, the e2e workflow covers setup, scoring and the start of the server, but
no browser.
