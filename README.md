<p align="center">
  <img src="cks-dojo-logo.png" alt="cks-dojo logo" width="800">
</p>

# cks-dojo

A local exam simulator for the CKS (Certified Kubernetes Security
Specialist). Each exam runs on a dedicated multi-node minikube cluster. A
browser UI shows the tasks, terminals and a timer. Bash scripts set up the
cluster and score your answers. Inspired by
[ckad-dojo](https://github.com/TiPunchLabs/ckad-dojo).

> cks-dojo is not affiliated with or endorsed by the Linux Foundation, the
> CNCF or Killer Shell. CKS and Certified Kubernetes Security Specialist are
> trademarks of the Linux Foundation.

## Quick start

1. Install the tools and start the cluster: see
   [PREREQUISITES.md](PREREQUISITES.md).
2. Run `./cks-dojo.sh` and choose option 1, "Start a test exam". It asks for the
   exam and the mode, runs the setup and opens the exam in your browser.
3. Solve each question in `exam/course/<question-number>/`. All paths in the
   questions are relative to the repo root.
4. Click "End exam" to score. Stuck? Read
   `exams/cks-simulation<n>/solutions.md`.

The same from the command line, for exam 1:

```text
./cks-dojo.sh 1 setup --reset   # unsolved state, deletes old answer files
./cks-dojo.sh 1 exam            # starts the exam UI, does not run setup
./cks-dojo.sh 1 score           # scores without the UI
./cks-dojo.sh 1 recreate        # deletes and recreates the cluster
```

`exam` takes these options: `--strict`, `--new` (discard the session and
start again), `--duration <minutes>`, `--port <port>` and `--no-open`. The
first start builds `bin/cks-dojo-ui` with Go and needs network access once.

## Exams

| Exam | Name             | Questions | Notes                                                       |
| ---- | ---------------- | --------- | ----------------------------------------------------------- |
| `1`  | Jungle           | 20        | All six CKS domains. Question 11 installs Falco             |
| `2`  | Birds            | 20        | All six CKS domains. Falco in namespace `falco`             |
| `3`  | Ocean            | 20        | All six CKS domains. Changes the cluster in the most places |

Each exam takes 120 minutes, and 67% passes. The points per domain follow the weights of the CKS curriculum. All exams share the cluster
and `exam/course/`, and each exam uses its own namespaces. When you change to
another exam, run `setup --reset`.

## Modes

|                         | Practice                | Strict                                       |
| ----------------------- | ----------------------- | -------------------------------------------- |
| Pause                   | Yes                     | No                                           |
| Clock                   | Counts active time only | Wall clock from the start                    |
| Server stopped (Ctrl-C) | Clock pauses            | Clock runs on                                |
| After the end           | Result shows at once    | "Exam submitted", result after "Show result" |

## Before you start

- **Use a personal machine.** The exam UI gives a shell with your rights. It
  listens on 127.0.0.1 only and needs a token. See
  [docs/exam-ui.md](docs/exam-ui.md#security).
- **Some changes stay.** Setup does not undo all kube-apiserver and node
  changes of earlier attempts. If an exam acts strange, run
  `./cks-dojo.sh <n> recreate`. See
  [docs/cluster-changes.md](docs/cluster-changes.md).
- **Platforms.** macOS and Linux (Debian, Ubuntu, Fedora) with multi-node
  minikube and Calico. Windows and WSL2 are not supported. There are no
  AppArmor questions: seccomp works the same on all supported hosts.

## More documentation

- [docs/exam-ui.md](docs/exam-ui.md) - the exam UI, sessions, the exam shell
  and security.
- [docs/cluster-changes.md](docs/cluster-changes.md) - what each exam
  changes on the cluster and what its setup puts back.
- [docs/real-exam-differences.md](docs/real-exam-differences.md) - how
  cks-dojo differs from the real exam.
- [CONTRIBUTING.md](CONTRIBUTING.md) - repository layout, development, tests
  and manual checks.

## License

MIT, see [LICENSE](LICENSE).
