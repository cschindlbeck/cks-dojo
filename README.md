<p align="center">
  <img src="cks-dojo-logo.png" alt="cks-dojo logo" width="800">
</p>

# cks-dojo

A minimal, local CKS (Certified Kubernetes Security Specialist) exam simulator,
inspired by [ckad-dojo](https://github.com/TiPunchLabs/ckad-dojo). The exam
runs in a local browser UI with a task panel, browser terminals and a timer. It
sits on top of questions, an idempotent setup script, and bash-based scoring,
run against a dedicated multi-node minikube cluster.

## Quick start

Run `./cks-dojo.sh` without arguments to open an interactive menu: start an
exam, score an exam, or reset the cluster. Option 1 asks for the mode
(practice or strict), runs the setup, and opens the exam in your default
browser. The steps below do the same from the command line. Option 3 deletes
the `cks-dojo` minikube profile and discards an active exam session. It does
not ask for an exam: the next start creates the cluster again and runs the
setup of the exam you choose.

There are four exams with different questions: `1` (CKS Simulation 1), `2`
(CKS Simulation 2), `3` (CKS Simulation 3) and `4` (CKS Simulation 4). Exam 4
is a drill of 17 questions in 120 minutes for weak spots: node work with
`sudo -i`, kube-bench, Docker, Secret encoding, CiliumNetworkPolicy, Falco rule
syntax, audit policies, Falco as a plain binary on a node, NetworkPolicies that
must work end to end, checksums, CSRs, etcdctl, strace and kernel modules. The examples use exam 1. For another exam, use its
number instead.

1. Read [PREREQUISITES.md](PREREQUISITES.md) and start the cluster.
2. `./cks-dojo.sh 1 setup` puts the cluster objects of every question back
   to the unsolved state. Add `--reset` to also delete answer files from a
   previous attempt in `exam/course/`.
3. `./cks-dojo.sh 1 exam` starts the exam UI and opens it in the browser.
   See "Exam UI" below.
4. Solve each question in `./exam/course/<question-number>/` (see
   `exams/cks-simulation<n>/questions.md`). All paths in the questions are
   relative to the repo root.
5. Click "End exam" in the UI. This runs the scoring. Without the UI, run
   `./cks-dojo.sh 1 score`.
6. Stuck? Check `exams/cks-simulation<n>/solutions.md`.

The `exam` action does not run the setup. Run `setup` first.

```text
./cks-dojo.sh <n> exam [--strict] [--new] [--port <port>] [--no-open] [--duration <minutes>]
```

| Option                  | Effect                                                              |
| ----------------------- | ------------------------------------------------------------------- |
| `--strict`              | Strict mode for a new session (see the table below)                 |
| `--new`                 | Discard an existing session and start a new one                     |
| `--port <port>`         | Listen on this port of 127.0.0.1 (default: a free port)             |
| `--no-open`             | Do not open a browser. Open the URL from the terminal yourself      |
| `--duration <minutes>`  | Exam length for a new session (default: `EXAM_DURATION`)            |

The script builds `bin/cks-dojo-ui` with Go on first use, and again when a file
under `ui/` changed. The first build downloads three Go modules, so it needs
network access once.

There are two modes. You choose one when you start a new session.

|                         | Practice                          | Strict                                       |
| ----------------------- | --------------------------------- | -------------------------------------------- |
| Pause                   | Yes                               | No                                           |
| Clock                   | Counts active time only           | Wall clock from the start                    |
| Server stopped (Ctrl-C) | Clock pauses                      | Clock runs on                                |
| After the end           | Result shows at once              | "Exam submitted", result after "Show result" |

Only one session exists at a time. Its state lives in `exam/.session/`
(git-ignored). Without `--new`, `./cks-dojo.sh <n> exam` resumes an active
session and shows the result of an ended session. A resume never runs setup and
never deletes answer files. `--strict` and `--duration` apply only to a new
session. A session of another exam number needs `--new`. If you resume a strict
session after its deadline, the exam ends and gets scored at once. While a
server runs in one terminal, a second start (TUI or CLI) stops with the PID of
that server and runs no setup.

Setup does not undo kube-apiserver changes from Questions 1, 6 and 10 of exam
1, Question 17 of exam 2 and Question 10 of exam 4. With etcd encryption on, a restored manifest
would make the encrypted Secrets unreadable. If the manifest still has these
flags, setup prints a warning. Then recreate the cluster.

All exams use the same `cks-dojo` cluster and the same `exam/course/`
directory. Each exam uses its own namespaces. Run `setup --reset` when you
change to another exam, so that no answer files of the other exam are left.
You can run the exams in any order. The Falco in namespace `falco` is shared
by exam 2 (Question 18), exam 3 (Question 17) and exam 4 (Question 9). Each
setup resets it: exam 1 starts without Falco (Question 11 installs it), and
exams 2, 3 and 4 start with exactly one Falco in namespace `falco`. When that Falco is already there and
unchanged, the setup keeps it.

Exam 3 makes cluster-wide changes: Calico WireGuard, flags of
kube-controller-manager and kube-scheduler, sshd on `cks-dojo-m02`, seccomp
profile files on both nodes, a bootstrap token, and ClusterRoles and
ClusterRoleBindings. The exam 3 setup reverts them. Exams 1 and 2 ignore them.
A broken sshd on `cks-dojo-m02` blocks the exam 1 and exam 2 setups. The exam 3
setup (with a fallback for the docker driver) or `./cks-dojo.sh 3 recreate`
repairs it. Question 7 of exam 3 leaves a weak sshd configuration on
`cks-dojo-m02` (root login and password login on) until the exam 3 setup runs
again. With the docker driver, the SSH port of the node is bound to 127.0.0.1
only. On Linux, the host can also reach the node IP
(`minikube -p cks-dojo ip -n cks-dojo-m02`) directly, so every local user can
reach this sshd.

Exam 4 makes these node changes: it starts the Docker daemon on
`cks-dojo-m02` (Kubernetes keeps using containerd), sets mode 644 on
`/etc/kubernetes/admin.conf` and `/var/lib/kubelet/config.yaml`, and removes
the user `etcd` on `cks-dojo`. It also installs the CiliumNetworkPolicy CRD
from GitHub (Cilium itself does not run). On `cks-dojo-m02`, it copies the
Falco binary, `/etc/falco` and `/usr/share/falco` from the Falco image, and
installs `strace` with `apt-get` (network once), and replaces the `.conf`
files in `/etc/modprobe.d/` (no module is loaded or unloaded). On `cks-dojo`, it copies
`etcdctl` from the etcd image to `/usr/local/bin/` and creates
`/opt/cks/downloads/`. The exam 4 setup resets them. The other exams ignore
them.

Want a clean cluster? `./cks-dojo.sh 1 recreate` deletes the `cks-dojo`
minikube profile, creates it again, and runs `setup --reset`. It asks for
confirmation first; add `--yes` to skip the prompt.

Prefer running things directly? `cd exams/cks-simulation1 && ./setup.sh` /
`./run-scoring.sh` still works exactly as before - `cks-dojo.sh` is a thin
convenience wrapper, not a replacement.

## Exam UI

`./cks-dojo.sh <n> exam` starts a local server (`bin/cks-dojo-ui`) and prints
the URL, the mode and the remaining time. It logs session events in that
terminal. Press Ctrl-C to stop it. In practice mode this pauses the clock.

- **Layout.** The task panel is on the left, the terminal on the right. Drag
  the border to resize. Above the panel: a task dropdown with a marker for the
  current, visited and flagged questions, and Previous and Next buttons.
- **Timer.** A bar and the text "Time remaining: N minutes". Alerts appear at 30,
  15 and 5 minutes. The server owns the clock. A browser refresh, a closed tab
  or a server restart does not reset it. After a server restart, a practice
  session comes back paused. Resume it in the browser. Laptop sleep counts as
  exam time in strict mode and in a practice session that is not paused.
- **Lost connection.** If the browser loses the connection to the server, the
  top bar shows "Connection to the exam server lost. Reconnecting..." and the
  timer stops until the connection is back.
- **Pause.** Practice mode only. The pause overlay hides the questions, and the
  server drops terminal input while paused. A pause is a break, not extra work
  time.
- **Flags.** "Flag this to return to later" marks a question. The end dialog
  lists the flagged questions and the questions you never opened.
- **End and scoring.** "End exam" always asks for confirmation. Then the server
  runs the unchanged `run-scoring.sh`. The result view shows the points per
  question, the pass and fail criteria, the total and PASS or FAIL. In strict
  mode, the UI first shows "Exam submitted" and waits for "Show result". The
  server terminal hides the result in strict mode too. The scoring log is in
  `exam/.session/scoring.log`. When the time runs out, the exam ends and gets
  scored by itself.
- **Scoring failed.** Before scoring, the server checks that the cluster
  answers. If it does not, the result says "Scoring failed: cluster not
  reachable". Start the cluster and click "Retry scoring".
- **Terminal tabs.** Up to 6 terminals. Click `+` for a new one. A refresh keeps
  the scrollback. Shells do not survive a restart of the server.
- **Copy and paste.** Ctrl+Shift+C and Ctrl+Shift+V. In Chrome, Ctrl+Shift+C can
  open DevTools instead (the browser owns this shortcut).
- **Docs menu.** Links to the sites the real exam allows. Each opens in a new
  tab:
  - https://kubernetes.io/docs/
  - https://kubernetes.io/blog/
  - https://falco.org/docs/
  - https://etcd.io/docs/
  - https://kubernetes-sigs.github.io/bom/cli-reference/
  - https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/
  - https://docs.cilium.io/
  - https://istio.io/latest/docs/
- **Close warning.** The browser asks before it closes the page while the exam
  runs. Closing it anyway loses nothing.

### The exam shell

Each terminal runs bash from the repo root. It has the `k` alias and kubectl
completion, and it does not load your `~/.bashrc`. It uses its own kubeconfig,
`exam/.session/kubeconfig`, that holds only the exam's minikube context. Your
global kubeconfig and its current context are never changed. The exam shell
keeps its own history file, `exam/.session/bash_history`, and does not touch
your `~/.bash_history`. The other files in `exam/.session/` are
`session.json`, `bashrc`, `scoring.log` and `lock`.

Stay in the shell that the UI gives you. A nested login shell (`bash -l`) or
tmux inside the exam shell can load your own profile, and with it a global
`KUBECONFIG`. Then kubectl can reach your other clusters.

### Security

The web terminal gives code execution with your rights. The server protects it
like this:

- It listens on 127.0.0.1 only. No option changes that.
- A random token is made at each server start. The URL carries it once. Then an
  HttpOnly, SameSite=Strict cookie replaces it.
- The server checks the Host and Origin headers, and sends no CORS headers.
- All assets are embedded. The UI makes no network requests.
- Use it on a personal machine only. Browsers scope cookies by host, not by
  port, so another local user's server on 127.0.0.1 could get your cookie. The
  URL with the token also shows in the process list for a moment.

## Differences from the real exam

Source: https://docs.linuxfoundation.org/tc-docs/certification (checked
2026-11-13). "Confirmed" means the Linux Foundation docs say it. The other rows
come from screenshots or are unknown.

| Topic                 | Real exam                                                                              | Status           | cks-dojo                                                 |
| --------------------- | -------------------------------------------------------------------------------------- | ---------------- | -------------------------------------------------------- |
| Tasks                 | 15 to 20                                                                               | Confirmed        | 20                                                       |
| Pass score            | 67%                                                                                    | Confirmed        | 67%                                                      |
| Points per task       | Unknown                                                                                | Not confirmed    | Shown, from `questions.md`                               |
| Navigation            | Task dropdown, next arrow, "Flag this to return to later", "I am satisfied, next"      | Screenshots only | Dropdown, Previous, Next, flag                           |
| Previous button       | Unknown                                                                                | Not confirmed    | Yes                                                      |
| Notepad               | Unknown                                                                                | Not confirmed    | No                                                       |
| Clusters              | One SSH host per task, back to `base` after each task. No `kubectl config use-context` | Confirmed        | One cluster and one shell host, not modeled              |
| Result                | Email within 24 hours, no result per task                                              | Confirmed        | Practice shows it at once. Strict hides it until you ask |
| Shell tools           | `k` alias, bash completion, `yq`, `curl`, `wget`, `man`                                | Confirmed        | `k` alias and completion                                 |
| vim, nano, tmux, jq   | Unknown                                                                                | Not confirmed    | vim and nano expected on your host                       |
| Several terminals     | Terminal has a "Tabs" menu                                                             | Screenshots only | Terminal tabs                                            |
| Copy and paste        | Ctrl+Shift+C, Ctrl+Shift+V. Ctrl+W closes things                                       | Confirmed        | Copy and paste keys. Close warning                       |
| Pod-to-Pod encryption | Cilium or Istio                                                                        | Not confirmed    | Calico WireGuard                                         |

Duration (2 hours), the task panel on the left and the allowed docs match the
real exam. The timer text matches. The bar look comes from screenshots.

## What's here

- `exams/cks-simulation1/` - 20 questions across all six CKS curriculum domains.
  153 points total, 67% (103 points) to pass. The points per domain follow
  the weights of the CKS curriculum v1.37
  (https://github.com/cncf/curriculum). `ui/internal/exam/questions_test.go`
  checks this within 2 percentage points.

  | Domain                                   | Weight | Questions          | Points | Share |
  | ---------------------------------------- | ------ | ------------------ | ------ | ----- |
  | Cluster Setup                            | 15%    | 1, 2, 6            | 24     | 15.7% |
  | Cluster Hardening                        | 15%    | 3, 12, 13          | 22     | 14.4% |
  | System Hardening                         | 10%    | 4, 14              | 15     | 9.8%  |
  | Minimize Microservice Vulnerabilities    | 20%    | 7, 8, 10, 15       | 31     | 20.3% |
  | Supply Chain Security                    | 20%    | 9, 16, 17, 18      | 31     | 20.3% |
  | Monitoring, Logging and Runtime Security | 20%    | 5, 11, 19, 20      | 30     | 19.6% |
- `exams/cks-simulation2/` - 20 other questions across the same six domains,
  with the same total (153 points, 103 to pass). Its setup installs Falco with
  Helm in namespace `falco` (Question 18), so it needs network access.

  | Domain                                   | Weight | Questions          | Points | Share |
  | ---------------------------------------- | ------ | ------------------ | ------ | ----- |
  | Cluster Setup                            | 15%    | 1, 2, 3            | 22     | 14.4% |
  | Cluster Hardening                        | 15%    | 4, 5, 6            | 22     | 14.4% |
  | System Hardening                         | 10%    | 7, 8               | 15     | 9.8%  |
  | Minimize Microservice Vulnerabilities    | 20%    | 9, 10, 11, 12      | 32     | 20.9% |
  | Supply Chain Security                    | 20%    | 13, 14, 15, 16     | 31     | 20.3% |
  | Monitoring, Logging and Runtime Security | 20%    | 17, 18, 19, 20     | 31     | 20.3% |
- `exams/cks-simulation3/` - 20 other questions across the same six domains,
  with the same total (153 points, 103 to pass). It changes the cluster in more
  places than the other exams (see above). Its setup installs Falco with Helm
  in namespace `falco` (Question 17), so it needs network access.

  | Domain                                   | Weight | Questions          | Points | Share |
  | ---------------------------------------- | ------ | ------------------ | ------ | ----- |
  | Cluster Setup                            | 15%    | 1, 2, 3            | 23     | 15.0% |
  | Cluster Hardening                        | 15%    | 4, 5, 6            | 22     | 14.4% |
  | System Hardening                         | 10%    | 7, 8               | 15     | 9.8%  |
  | Minimize Microservice Vulnerabilities    | 20%    | 9, 10, 11, 12      | 31     | 20.3% |
  | Supply Chain Security                    | 20%    | 13, 14, 15, 16     | 31     | 20.3% |
  | Monitoring, Logging and Runtime Security | 20%    | 17, 18, 19, 20     | 31     | 20.3% |
- `scripts/lib/common.sh` - shared print/scoring helpers used by every exam.
- `scripts/lib/falco.sh` - removes the Falco of other exams during setup.
- `ui/` - source of the exam UI: a Go server with the embedded frontend in
  `ui/web/`. The build output goes to `bin/` (git-ignored).

## Known limitations (v1)

- Targets multi-node minikube + Calico only (see PREREQUISITES.md). Other
  cluster targets aren't supported yet.
- Runs on macOS and Linux (Debian, Ubuntu, Fedora). Windows and WSL2 are not
  supported.
- No AppArmor questions - seccomp is used instead, since it works identically
  across all supported hosts (see PREREQUISITES.md for why).
- Shells do not survive a restart of the UI server. After a minikube restart,
  restart the UI server too, because the API port can change.
- A background job that ignores SIGHUP survives a closed terminal tab or a
  server stop.
- The exam UI is for a personal machine only (see "Security" above).
- Two visible browser windows on the same terminal both answer terminal
  queries, so the shell gets each answer twice.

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

### Manual checks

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
