# CKS Dojo: Browser Exam Mode Design

Date: 2026-11-13
Status: owner decisions of 2026-11-13 included (approach A, pause in practice
mode only, docs link list, cookie kept, cks-dojo context only)

## Intent

cks-dojo has good questions and scoring, but it does not feel like the exam.
The candidate reads a Markdown file, uses their own terminal, and times
themselves. The real CKS exam is a 120-minute session in a PSI remote desktop
with a task panel, a terminal and a clock that never stops.

This change adds a local web UI that reproduces that pressure and that
workflow: tasks on the left, a real terminal on the right, a clock owned by the
server, flags, and an "End exam" step that runs the existing bash scoring.

The existing scripts stay. The UI is an addition.

## Goals

- After "Start" in the TUI, a browser opens with the exam UI.
- Split layout: task panel on the left, interactive terminal on the right.
- Free navigation between questions, with flagged and visited markers.
- A countdown from `EXAM_DURATION` that survives a browser refresh, a closed
  tab and a server restart.
- Session state on disk. A reconnect restores everything.
- End of exam runs the unchanged `run-scoring.sh` and shows the result.
- Two modes: practice and strict (see "Modes").
- All exam data comes from the selected `exams/cks-simulationN/` directory.

## Non-goals

- Multi-user use or remote hosting.
- Changes to question content or scoring logic.
- A second exam.
- A model of the real exam's "one SSH host per task" setup. The questions
  already tell the candidate to use `minikube ssh`. A host model would change
  question content.
- A notepad. The Linux Foundation docs do not confirm that one exists.
- A browser or editor inside the UI (the real desktop has Firefox and
  VSCodium). The candidate uses their own browser tabs.

## Anti-goals

- The web terminal must never be reachable by another machine, another local
  user, or a web page in the candidate's browser.
- The UI must never change the candidate's global kubeconfig or its current
  context.
- Nothing in this change may talk to a cluster other than the exam's minikube
  profile (owner rule, 2026-11-13). The owner's kubeconfig holds company
  contexts with admin rights. Every `kubectl` call of the server carries an
  explicit `--context <MINIKUBE_PROFILE>`. No call relies on the current
  context. The exam shell sees only the isolated kubeconfig. Automated tests
  never contact a real cluster: they use a fake `kubectl` on `PATH`.
- A resume must never run `setup.sh` again. Setup re-applies the intentional
  misconfigurations (for example kubelet anonymous auth in question 4) and
  would undo the candidate's work.
- Scoring must not be reimplemented outside bash.

## Real-exam facts (checked 2026-11-13)

Source: Linux Foundation certification docs
(`docs.linuxfoundation.org/tc-docs/certification`), the CKS product page and
the CNCF curriculum PDF v1.37.

| Topic | Real exam | Status | In the dojo |
|---|---|---|---|
| Duration | 2 hours | Confirmed | `EXAM_DURATION` from `exam.conf` |
| Tasks | 15 to 20 | Confirmed | 11 (content is out of scope) |
| Pass score | 67% | Confirmed | `exam.conf` says 66%, not changed here |
| Weight per task shown | Unknown | Not confirmed | Points are shown, from `questions.md` |
| Task panel on the left, resizable | Yes | Confirmed | Same |
| Timer | Shrinking bar, text "Time remaining: N minutes", alerts at 30, 15 and 5 minutes | Text confirmed, bar look from screenshots | Same |
| Navigation | Task dropdown "Task 1 of 16", next arrow, "Flag this to return to later", "I am satisfied, next" | Screenshots only | Dropdown, Previous, Next, flag toggle |
| Previous button | Unknown | Not confirmed | Built, it is a requirement |
| Notepad | Unknown | Not confirmed | Not built |
| Clusters | One SSH host per task, return to `base` after each task. No `kubectl config use-context` | Confirmed | Not modeled |
| Allowed docs | See "Docs links" | Confirmed | Link list |
| Result | Email within 24 hours, no result per task | Confirmed | Strict mode hides the result until the candidate asks |
| Shell conveniences | `k` alias, bash completion, `yq`, `curl`, `wget`, `man` | Confirmed | `k` alias and completion |
| vim, nano, tmux, jq | Unknown | Not confirmed | vim and nano expected on the host |
| Several terminals | Terminal has a "Tabs" menu | Screenshots only | Terminal tabs |
| Copy and paste | Ctrl+Shift+C, Ctrl+Shift+V. Ctrl+W closes things | Confirmed | Both keys supported, close warning |
| Kubernetes version | v1.37 | Confirmed | `--kubernetes-version=stable`, not changed |

## Approaches

Three approaches were compared. The owner picked A.

**A. One Go binary (picked).** One process owns the clock, the session file,
the shells and the scoring run. The frontend (vanilla JS, vendored xterm.js)
is embedded in the binary. All security checks live in one place on one port.
Cost: Go becomes a prerequisite, because the binary is built locally.

**B. ttyd plus a small server.** ttyd gives the terminal, but a second server
is still necessary for questions, clock and state. That means two processes,
two ports, a cross-origin iframe and two token checks. ttyd starts a new shell
per connection, so a shell that survives a refresh needs tmux. More
prerequisites, weaker control of security.

**C. Script runtime (Python or Node).** Python has a PTY in the standard
library but no WebSocket, so it needs a dependency and a venv, or self-written
protocol code in the security path. Node needs `node-pty`, a native addon.
No compile step, but a heavier and more fragile install than one binary.

## Modes

The candidate selects the mode at start.

| | Practice | Strict |
|---|---|---|
| Pause | Yes | No |
| Clock | Counts active time only | Pure wall clock from the start time |
| Server stopped (Ctrl-C) | Clock pauses | Clock runs on |
| Server started again after the deadline | Not applicable | Exam is ended and scored at once |
| After end | Result shows at once | "Exam submitted" only, result after "Show result" |

A pause is a break, not extra work time: the UI hides the question and the
server drops terminal input while the session is paused.

## User flow

### Start (TUI, option 1)

1. Select the exam (existing behavior).
2. Look for an existing session in `exam/.session/` (see "Existing session").
   If another server holds the session, show its PID and go back to the
   menu. A resume skips steps 3 and 4.
3. Ask for the mode: practice or strict.
4. Ask to delete old answer files and run setup (existing behavior). If setup
   fails, go back to the menu.
5. Run `./cks-dojo.sh <n> exam` with the selected options.

Every question comes before the first action, so Ctrl-C at a question ends
the TUI as at the main menu.

The TUI reads the session with `cks-dojo-ui status --repo-root <dir>`. It
prints one line and changes no file: `none`, `active <n> <mode> <minutes>`,
`ended <n>`, `unreadable <path>`, or `locked <pid>` when another process holds
the session lock (`<pid>` is `unknown` when the lock file holds none).

### New CLI action

```
./cks-dojo.sh <n> exam [--strict] [--new] [--port <port>] [--no-open] [--duration <minutes>]
```

- Builds `bin/cks-dojo-ui` if it is missing or older than a file under `ui/`
  (`go build`). If Go is missing, it prints an error that points to
  `PREREQUISITES.md`.
- Then replaces itself with the binary (`exec`).
- Does not run setup. This matches the existing granular CLI
  (`setup`, `score`, `recreate`). The TUI composes the steps.
- Without `--new`, an active session is resumed. With `--new`, an existing
  session is discarded.
- `--strict` applies only to a new session. A resumed session keeps its mode.
- `--duration` overrides `EXAM_DURATION` for a new session. It exists for
  manual tests of the timeout and for short practice runs.
- The existing actions `setup`, `score` and `recreate` do not change.

### Server terminal

The server prints the URL (with token), the mode and the remaining time.
It then logs session events: browser connected, paused, resumed, ended,
and the `TOTAL` line of the scoring. The server keeps running after the exam
ends, so the result stays visible.

Ctrl-C stops the session cleanly: in practice mode the clock pauses, the
state is saved, the shells get SIGHUP and then SIGKILL, and the process exits
with code 0 so the TUI returns to its menu without an error. SIGTERM and
SIGHUP (a closed terminal window) stop it the same way.

### Existing session

Only one session exists at a time, because there is one cluster and one
`exam/course/` directory.

| Found | TUI | CLI `exam` |
|---|---|---|
| No session | New session | New session |
| Active session (running or paused, time left) | Ask: resume, new (discard old), back | Resume. `--new` discards. |
| Strict session, deadline passed while the server was down | Same question. Resume ends and scores at once. | Same |
| Ended session | Ask: view result, new, back | Shows the result. `--new` discards. |
| Session of another exam number | Same as above, the prompt names the other exam | Error that names the other exam, unless `--new` |
| Session file unreadable or wrong version | Error with the file path. No automatic delete. `--new` discards. | Same |
| Another server process holds the session lock | Error with the PID before any setup. Back to the menu. | Error with the PID. Exit. |

A resume never runs setup and never deletes answer files.

## UI

```
+----------------------------------------------------------------------------+
| CKS Simulation 1 [practice]  [=====Time remaining: 87 minutes====   ]      |
|                                          [Pause] [Docs v] [End exam]       |
+------------------------------------+---------------------------------------+
| [Task 3 of 11 v] [< Prev] [Next >] | [Term 1] [Term 2] [+]                 |
|                                    |                                       |
| Question 3 | RBAC Least Privilege  | candidate@cks-dojo:~/cks-dojo$ k get  |
| 8 points | Cluster Hardening       | ...                                   |
|                                    |                                       |
| (metadata table)                   |                                       |
|                                    |                                       |
| Task                               |                                       |
| ServiceAccount viewer-bot exists   |                                       |
| in namespace rbac-lab ...          |                                       |
|                                    |                                       |
| [ ] Flag this to return to later   |                                       |
+------------------------------------+---------------------------------------+
                                     ^ drag to resize
```

- **Top bar.** Exam name, mode, timer bar with "Time remaining: N minutes",
  Pause (practice only), Docs menu, End exam.
- **Timer.** The bar shrinks with the remaining time. The text shows whole
  minutes, as in the real exam, and seconds in the last minute. Alerts appear
  at 30, 15 and 5 minutes. The client computes the display from the server's
  remaining time. The server decides when the exam ends.
- **Task dropdown.** Lists all questions with number, title and points. Each
  entry shows a marker for current, visited and flagged. A click jumps to that
  question.
- **Question panel.** Number, title, points and domain as a header. Below it
  the question body from `questions.md`, rendered as HTML, including the
  metadata table and code blocks.
- **Flag.** A toggle per question with the real exam's label.
- **Splitter.** The border between the panels can be dragged. The position is
  kept in `localStorage` (a convenience only).
- **Terminal tabs.** Terminal 1 always exists. "+" opens another shell, up to
  6. Tabs other than the first can be closed after a confirmation.
- **Pause overlay.** Covers both panels with "Exam paused" and a Resume
  button.
- **End dialog.** Always asks for confirmation. It lists the flagged questions
  and the questions that were never visited.
- **Result view.** Replaces the question panel. The terminal stays visible.
  A switch goes back to the questions (read only navigation).
  - Practice: a table with score and maximum per question, the pass and fail
    criteria per question, total, threshold, PASS or FAIL.
  - Strict: "Exam submitted. In the real exam the result arrives by email
    within 24 hours." and a "Show result" button. After that, the same table.
  - If scoring failed: the scoring log (ANSI codes removed, last 64 KiB) and
    a "Retry scoring" button. `scoring.log` on disk stays complete.
- **Close warning.** The page asks before the tab closes while the exam runs.
  No state is lost if the candidate closes it anyway.
- **Docs menu.** See "Docs links".

Terminal input is blocked on the server side while the session is paused,
while scoring runs, and in strict mode between the end and "Show result".
At all other times after the end, the terminal stays usable, so the candidate
can inspect what went wrong.

## Architecture

```
cks-dojo.sh <n> exam ──exec──> bin/cks-dojo-ui (Go, 127.0.0.1:<port>)
                                  ├─ exam      exam.conf + questions.md -> model + HTML
                                  ├─ session   state, clock, exam/.session/session.json
                                  ├─ term      PTY shells, scrollback buffers
                                  ├─ scoring   runs run-scoring.sh, parses its output
                                  ├─ server    HTTP API, SSE, WebSocket, security checks
                                  └─ web       embedded static frontend (vanilla JS, xterm.js)
```

### Layout in the repo

```
ui/                      Go module (own go.mod), all new Go and JS code
  main.go
  internal/exam/
  internal/session/
  internal/term/
  internal/scoring/
  internal/server/
  web/                   index.html, app.js, app.css
  web/vendor/xterm/      pinned xterm.js, fit addon, LICENSE, VERSIONS (with SHA-256)
bin/                     build output, git-ignored
exam/.session/           runtime state, git-ignored
```

### Component: exam

- **Config.** `exam.conf` is bash, with arrays. The binary does not parse bash
  syntax itself. It runs `bash`, sources the file, and prints the scalar keys
  it needs: `EXAM_NAME`, `EXAM_ID`, `EXAM_DURATION`, `TOTAL_QUESTIONS`,
  `TOTAL_POINTS`, `PASSING_PERCENTAGE`, `MINIKUBE_PROFILE`, `QUESTIONS_FILE`,
  `LOCAL_PATH_PREFIX`.
- **Question format.** No format change is necessary. The parser rules:
  - A question starts at a line that matches
    `^## Question (\d+) \| (.+) \| (\d+) points?\s*$` outside a fenced code
    block. It ends before the next such line or at the end of the file.
  - Text before the first question (title and preamble) is not shown.
  - A trailing `---` rule of a block is removed.
  - The first table in the block is the metadata table. Its rows are
    `| **Key** | value |`. The row `CKS Domain` gives the domain for the
    header. A missing row gives an empty domain, not an error.
  - The body (everything after the heading, table included) is rendered with
    goldmark and the GFM extension. Raw HTML in Markdown is not passed
    through.
- **Validation at start.** Question numbers are 1..N without gaps, N equals
  `TOTAL_QUESTIONS`, the points in the headings add up to `TOTAL_POINTS`, and
  a `Points` row in the table equals the heading. On a mismatch the server
  does not start and names the problem.

### Component: session

State file `exam/.session/session.json`, written atomically (temp file, then
rename), mode 0600, directory mode 0700.

```json
{
  "version": 1,
  "exam_id": "cks-simulation1",
  "exam_number": "1",
  "mode": "practice",
  "status": "running",
  "started_at": "2026-11-13T09:00:00Z",
  "questions": 11,
  "duration_ms": 7200000,
  "elapsed_ms": 1310000,
  "running_since": "2026-11-13T09:40:00Z",
  "last_heartbeat": "2026-11-13T09:52:10Z",
  "current": 3,
  "visited": [1, 2, 3],
  "flagged": [2],
  "ended_at": null,
  "end_reason": null,
  "result_revealed": false,
  "result": null
}
```

- `status` is one of `running`, `paused`, `scoring`, `ended`.
- `end_reason` is `user` or `timeout`.
- **Clock, practice.** Remaining time is
  `duration - elapsed - (now - running_since)`. Pause adds the running span to
  `elapsed_ms` and clears `running_since`. Resume sets it again. A clean
  server stop is a pause. The server writes `last_heartbeat` every 10 seconds.
  After a crash, the running span counts only up to the last heartbeat.
- **Clock, strict.** Remaining time is `started_at + duration - now`. No pause
  exists. If the deadline passed while the server was down, the server ends
  and scores the exam when it starts.
- All clock math uses wall-clock time, so laptop sleep counts as elapsed time
  in strict mode and in an unpaused practice session.
- The clock is behind an interface, so tests use a fake clock.
- The first question is marked visited when the session starts.
- A lock file in `exam/.session/` (held with `flock`) makes sure that only one
  server process uses the session.
- `result` holds the parsed scoring result (see "scoring") after the end.

### Component: term

- Each terminal is one shell process on a PTY (`creack/pty`). Shells live as
  long as the server process. A question switch, a refresh or a closed browser
  tab does not affect them.
- Shells do not survive a server restart. After a restart, terminal 1 starts
  as a new shell. This is a stated limit.
- Each terminal keeps the last 512 KiB of output. A new WebSocket connection
  gets this buffer first, then live output. Several browser tabs can attach to
  the same terminal and all see the output.
- If the shell exits (for example the candidate types `exit`), the tab shows a
  message, and the next key press starts a new shell.
- **Shell.** bash, started interactive with a generated rc file in
  `exam/.session/bashrc`. The candidate's own `~/.bashrc` is not loaded, as
  the exam shell is a clean environment. The server picks the first `bash` on
  `PATH` with version 4.1 or later, otherwise `/bin/bash`.
- **Environment.** Inherited from the launcher (so `PATH` finds `minikube`,
  `helm`, `trivy`), plus `TERM=xterm-256color`, `KUBECONFIG` (below) and
  `HISTFILE=exam/.session/bash_history`, so the shell never reads or appends
  the candidate's `~/.bash_history`.
  The working directory is the repo root.
- **rc file content.** `alias k=kubectl`, bash-completion v2 if found in the
  usual Homebrew and Linux paths, `kubectl completion bash`, completion for
  `k`, and a short prompt. The server types nothing into the shell.
- **kubeconfig.** At each server start, the server writes
  `kubectl config view --minify --flatten --context <MINIKUBE_PROFILE>` to
  `exam/.session/kubeconfig` (mode 0600). The shell's `KUBECONFIG` points to
  it. Result: the `cks-dojo` context is active, the context name still works
  with `--context cks-dojo`, the global kubeconfig stays unchanged, and the
  exam shell has no other clusters. If the command fails (cluster not started,
  context missing), the server does not start and says how to fix it.
  Limit: if minikube is restarted during a session, the API port can change.
  The candidate then restarts the UI server.
- **Missing conveniences.** If bash is older than 4.1, bash-completion v2 is
  missing, or `vim` or `nano` is not on `PATH`, the server prints a warning
  with the fix and continues.
- **Keys.** Ctrl+Shift+C copies, Ctrl+Shift+V pastes, as in the real exam.

### Component: scoring

- Runs `bash <exam-dir>/run-scoring.sh` unchanged, with the server's own
  environment (not the session kubeconfig), and a 15-minute limit.
- Combined output goes to `exam/.session/scoring.log`.
- The parser strips ANSI colors and reads the existing output contract:
  - `Question N | Title (X points)` starts a question block.
  - `[PASS] text` and `[FAIL] text` are criteria of the current block.
  - `Question N score: X / Y` gives the score per question.
  - `TOTAL: X / Y -- PASS|FAIL (threshold: T)` gives the verdict.
- The verdict and the threshold come from the script. The server does not
  compute them again.
- **Cluster probe.** `run-scoring.sh` always exits with 0 and always prints a
  `TOTAL` line. With a stopped cluster it reports a valid-looking
  `0 / N -- FAIL`. So the server first asks the API server for `/readyz`
  (`kubectl --context <MINIKUBE_PROFILE> get --raw /readyz`, 10-second limit).
  If the probe fails, the script does not run and the result is
  "scoring failed: cluster not reachable".
- If the probe fails, the script exits with an error, runs into the limit, or
  prints no `TOTAL` line, the result is "scoring failed". The session status
  is `ended`, the result has no score, and the UI shows the reason, the raw
  log and a "Retry scoring" button. A retry runs the probe and the script
  again. A successful result is final and cannot be scored again from the UI
  (`./cks-dojo.sh <n> score` still works).
- The same probe runs when a new session starts. If it fails, the server does
  not start. On a resume it gives only a warning, so a strict session whose
  deadline passed while the machine was off still ends, with
  "scoring failed" and a retry.
- No change to `run-scoring.sh`, `scoring-functions.sh` or `common.sh`.

### Component: server

Listens on `127.0.0.1:<port>`. The default port is a free port chosen by the
OS. `--port` sets a fixed one.

| Route | Purpose |
|---|---|
| `GET /?token=...` | Checks the token, sets the cookie, redirects to `/` |
| `GET /` and `/static/...` | App shell and embedded assets |
| `GET /api/exam` | Exam metadata, all questions as rendered HTML, docs links |
| `GET /api/state` | Session state snapshot |
| `GET /api/events` | Server-sent events: a state snapshot on each change, plus a keep-alive |
| `POST /api/current` | Set the current question, mark it visited |
| `POST /api/flag` | Set or clear a flag |
| `POST /api/pause`, `POST /api/resume` | Practice only. Strict answers 409. |
| `POST /api/end` | End the exam and start scoring. Idempotent. |
| `POST /api/reveal` | Strict: make the result visible |
| `POST /api/score/retry` | Only after a failed scoring. In strict mode only after `reveal` (409 before). |
| `POST /api/terminals`, `DELETE /api/terminals/{id}` | Open or close a terminal |
| `GET /ws/term/{id}` | WebSocket: binary frames for terminal data, JSON text frames for resize |

The state snapshot holds: mode, status, remaining milliseconds, current,
visited, flagged, the terminal list, and the result. In strict mode the server
leaves the result out of every response until `reveal`. The hiding is on the
server, not only in the UI.

When the timer reaches zero, the server ends the exam by itself: status
`scoring`, then `ended`. Open browsers learn it through the event stream.

## Security

A web terminal is remote code execution with the candidate's rights. The
threats are: other machines on the network, other local users, and web pages
in the candidate's browser (CSRF, cross-site WebSocket hijacking, DNS
rebinding).

Measures:

1. **Loopback only.** The listener binds to the literal `127.0.0.1`. No flag
   exists to bind elsewhere.
2. **Token.** 32 random bytes from the OS, new for each server process, kept
   in memory only. The opened URL carries it once. The server sets a cookie
   (`HttpOnly`, `SameSite=Strict`, name includes the port) and redirects to
   `/`, so the token leaves the address bar. Every other route requires the
   cookie. Compare in constant time.
3. **Host check.** The `Host` header must be exactly `127.0.0.1:<port>`.
   This stops DNS rebinding.
4. **Origin check.** Every WebSocket upgrade and every request that is not
   GET must carry `Origin: http://127.0.0.1:<port>`. A missing Origin is
   rejected. If `Sec-Fetch-Site` is present on these requests, it must be
   `same-origin`.
5. **No CORS.** The server sends no CORS headers. POST bodies must be
   `application/json`.
6. **Headers.** A strict Content-Security-Policy (`default-src 'self'`,
   `frame-ancestors 'none'`, inline styles only if xterm.js needs them),
   `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`,
   `Cache-Control: no-store`.
7. **No command building.** No request value reaches a command line. The
   terminal route carries raw bytes to an existing PTY. The scoring path comes
   from the exam directory given at start.
8. **Limits.** Request body size, WebSocket message size, terminal count,
   server timeouts.
9. **Files.** `exam/.session/` is 0700, its files are 0600.
10. **Offline.** All assets are embedded. No request leaves the machine.

Considered and not done:

- **TLS on loopback.** A self-signed certificate gives browser warnings and no
  protection against an attacker who can already read loopback traffic.
- **Unix socket.** Browsers cannot open one.
- **Token in a header or WebSocket subprotocol instead of a cookie.** A header
  token needs more secret handling in JS (session storage, a fetch-based
  event stream, a WebSocket handshake message). It would close the cookie
  limit below. The owner decided on 2026-11-13 to keep the cookie and to
  accept that limit.
- **Sandbox or container for the shell.** The shell must use the host's
  `minikube`, `kubectl` and files. Docker for the UI is excluded.
- **One-time URL token.** The candidate must be able to open the URL again
  after a browser restart.

Known limits. The tool targets a personal machine.

- The URL with the token is an argument of `open` or `xdg-open` for a moment,
  and is printed in the server terminal. On a shared multi-user machine
  another local user could read it from the process list.
- Browsers scope cookies by host, not by port. The browser sends the token
  cookie to every other server on `127.0.0.1` that the candidate opens. A
  hostile process that listens on loopback and gets a visit from the
  candidate's browser could take the cookie, forge `Host` and `Origin`, and
  attach to the terminal. A process of the same user already has the
  candidate's rights, so the real exposure is a server of another local user.
  The port in the cookie name only prevents a name clash. It does not close
  this.

## Docs links

A fixed list in the UI code, the same for all CKS exams. Each link opens in a
new browser tab. No embedding.

- https://kubernetes.io/docs/
- https://kubernetes.io/blog/
- https://falco.org/docs/
- https://etcd.io/docs/
- https://kubernetes-sigs.github.io/bom/cli-reference/
- https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/
- https://docs.cilium.io/
- https://istio.io/latest/docs/

The menu shows a note: "The real exam allows only these sites."

## Prerequisites and build

- New prerequisite: Go (a version that Go still supports; development uses
  1.27). Only for the UI. `setup`, `score` and `recreate` work without it.
- Recommended on macOS: `brew install bash bash-completion@2`, because
  `/bin/bash` is 3.2 and `kubectl` completion needs bash 4.1 or later.
- `vim` and `nano` on `PATH`.
- Go dependencies: `creack/pty`, one WebSocket library, `goldmark`.
- Frontend: no build step. Vanilla JS modules. xterm.js and its fit addon are
  vendored at a pinned version with checksums.
- No binary is committed. `bin/` and `exam/.session/` go into `.gitignore`.
- Supported: macOS (darwin) and Linux.

## Lint, tests, CI

- `make lint` keeps shellcheck and shfmt, and adds `gofmt`, `go vet`,
  `golangci-lint` for `ui/`, and Biome for `ui/web/` (vendor directory
  excluded). Biome runs through `npx` with a pinned version.
- `make test` runs `go test -race ./...` in `ui/`.
- `make build` builds `bin/cks-dojo-ui`.
- CI: the lint job gets the new tools with pinned versions. A new job builds
  and tests on Ubuntu and macOS.

Automated tests:

| Area | Cases |
|---|---|
| Question parsing | The real `exams/cks-simulation1/questions.md` (11 questions, 92 points, titles, domains). Fixtures: heading inside a code fence, missing table, points mismatch, gap in numbers. |
| Config | Values from a fixture `exam.conf` with arrays |
| Session state | Create, save, load. Flags, visited, current. State survives a simulated restart. Unreadable file is reported and not deleted. Lock refuses a second server. |
| Timer | Remaining time with a fake clock. Pause and resume in practice. Pause refused in strict. Timeout ends the exam exactly once. Practice restart counts up to the last heartbeat. Strict restart after the deadline ends and scores. |
| End flow | End leads to scoring and then ended. Second end is a no-op. Failed scoring and retry. Strict hides the result in every response until reveal. |
| Scoring parser | A fixture log. A fake exam whose `run-scoring.sh` uses the real `scripts/lib/common.sh`, so a format change there breaks the test. |
| Security | No token, wrong token, token exchange sets the cookie. Wrong Host. Wrong and missing Origin on POST and on WebSocket. No CORS headers. Wrong content type. |
| Terminal | Shell on a PTY echoes input. Buffer replay on reconnect. Resize. Input dropped while paused. |

Manual checks (listed in the plan and done before hand-over): layout and
Markdown rendering, typing and `vim` in the terminal, `k` completion,
terminal tabs, splitter, refresh and closed tab restore, pause and resume,
flag and end dialog, timeout with `--duration 2`, strict mode end and reveal,
Ctrl-C and resume in both modes, a retry after a scoring run with the cluster
stopped, a full scoring run against the cluster.

Linux is covered by the CI job (build and all automated tests, PTY tests
included). No manual browser run on Linux is part of this change.

The manual checks need a running `cks-dojo` minikube profile and use only
that context. The builder asks the owner before it starts Docker or creates
the profile. If the builder creates the profile, it uses
`minikube start --keep-context`, so the current context of the global
kubeconfig does not change.

## Documentation changes

- `README.md`: quick start with the exam mode, the new CLI action, and the
  limitations section (web UI and timer now exist).
- `PREREQUISITES.md`: Go, bash 4.1 or later with bash-completion v2, vim and
  nano.
- Two stale sentences that say "no automated timer": the comment above
  `EXAM_DURATION` in `exam.conf` and the preamble of `questions.md`. The
  preamble is not question content and is not shown in the UI. Note:
  `questions.md` has uncommitted edits of the owner (the "CKS Weight" rows).
  The builder edits only the preamble sentence and keeps those edits.

## Decisions made by the designer (please review)

1. Go code lives in `ui/` with its own `go.mod`, not at the repo root.
2. `exam.conf` is evaluated by bash, not parsed in Go.
3. State lives in a directory `exam/.session/` (state, kubeconfig, rc file,
   scoring log, lock), not in a single `exam/.session.json`.
4. CLI `exam` does not run setup. Only the TUI start does.
5. The token is new for each server start. A browser tab from before a
   restart needs the new URL.
6. The exam shell uses an own kubeconfig with only the `cks-dojo` context.
7. The exam shell does not load `~/.bashrc`.
8. Up to 6 terminal tabs. Shells do not survive a server restart.
9. The end dialog always asks, also when nothing is flagged.
10. After the end, the terminal stays usable (except in strict mode before
    "Show result").
11. Timer text in whole minutes, seconds only in the last minute.
12. `--duration` exists as an override.
13. JS lint with Biome through `npx`, Go lint with `golangci-lint`.
14. Docs links are one fixed list, not per exam.
15. Scoring is read from the text output of `run-scoring.sh`. An additive
    machine-readable output would be more robust, but it changes an existing
    script.
16. A cluster probe runs before scoring. An unreachable cluster gives
    "scoring failed" with a retry, not a score of 0.
17. Linux is verified by CI only.

## Left to the builder

- The choice of WebSocket library and exact dependency versions.
- The exact xterm.js version (latest stable at build time, pinned).
- Visual design details: colors, spacing, the marker symbols in the dropdown,
  the color steps of the timer bar.
- The exact Content-Security-Policy string.
- Internal Go types and the JSON field names of the API.

## Open points about the existing content (not part of this change)

- `PASSING_PERCENTAGE` is 66. The real exam needs 67%.
- Question 9 uses `trivy`, but Trivy docs are not on the real allowed list.
- The dojo has 11 tasks. The real exam has 15 to 20.
