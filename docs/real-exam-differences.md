# Differences from the real exam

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
