# Exam UI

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

## Sessions

Only one session exists at a time. Its state lives in `exam/.session/`
(git-ignored). Without `--new`, `./cks-dojo.sh <n> exam` resumes an active
session and shows the result of an ended session. A resume never runs setup and
never deletes answer files. `--strict` and `--duration` apply only to a new
session. A session of another exam number needs `--new`. If you resume a strict
session after its deadline, the exam ends and gets scored at once. While a
server runs in one terminal, a second start (TUI or CLI) stops with the PID of
that server and runs no setup.

## The exam shell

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

## Security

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

## Limitations

- Shells do not survive a restart of the UI server. After a minikube restart,
  restart the UI server too, because the API port can change.
- A background job that ignores SIGHUP survives a closed terminal tab or a
  server stop.
- Two visible browser windows on the same terminal both answer terminal
  queries, so the shell gets each answer twice.
