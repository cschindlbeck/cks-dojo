# Cluster changes

All exams share the `cks-dojo` cluster. This page lists what the setups and some
questions change, and what the setups put back.

Setup does not undo kube-apiserver changes from Questions 1, 6 and 10 of exam
1, and Question 17 of exam 2. With etcd encryption on, a restored manifest
would make the encrypted Secrets unreadable. If the manifest still has these
flags, setup prints a warning. Then recreate the cluster.

All exams use the same `cks-dojo` cluster and the same `exam/course/`
directory. Each exam uses its own namespaces. Run `setup --reset` when you
change to another exam, so that no answer files of the other exam are left. You
can run the exams in any order. The Falco in namespace `falco` is shared by
exam 2 (Question 18) and exam 3 (Question 17). Each setup resets it: exam 1
starts without Falco (Question 11 installs it), and exams 2 and 3 start with
exactly one Falco in namespace `falco`. When that Falco is already there and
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

Want a clean cluster? `./cks-dojo.sh 1 recreate` deletes the `cks-dojo`
minikube profile, creates it again, and runs `setup --reset`. It asks for
confirmation first; add `--yes` to skip the prompt.
