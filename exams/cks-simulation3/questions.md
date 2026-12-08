# CKS Simulation 3

> **Total Score**: 153 points | **Passing Score**: 67% (103 points)
>
> Duration: 120 minutes. Start the exam with ./cks-dojo.sh from the repo root. It runs the setup, opens the exam in your browser, and counts the time down.
>
> Solve each question under ./exam/course/N/ (mirrors the real exam's /opt/course/N/ convention).

---

## Question 1 | Tenant Isolation with NetworkPolicies | 9 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 9                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `tenant-a`                                           |
| **Resources**       | NetworkPolicy                                        |
| **File to create**  | `./exam/course/1/netpol.yaml`                        |

### Task

The namespace `tenant-a` runs the Deployment `api` with the Service `api-svc`
(port 80). It has no NetworkPolicies, so any Pod in the cluster can reach it.
The namespaces `tenant-b` and `observability` run other workloads. The Pods in
`observability` that carry the label `app=prometheus` scrape `api-svc`.

Create a NetworkPolicy `tenant-isolation` in `tenant-a` that applies to all
Pods in `tenant-a` and does the following:

1. Ingress is allowed only from Pods in `tenant-a`, and from Pods with the
   label `app=prometheus` in the namespace `observability`. Both conditions
   for the second source must hold at the same time. Allow only TCP port 80.
2. Egress is allowed only to Pods in `tenant-a`, and to DNS (UDP and TCP port
   53) in the namespace `kube-system`.
3. Apply the NetworkPolicy and save it to `./exam/course/1/netpol.yaml`.

---

## Question 2 | CIS Benchmark for Controller Manager and Scheduler | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `kube-system`                                        |
| **Resources**       | static Pods                                          |
| **File to create**  | `./exam/course/2/kube-bench.txt`                     |

### Task

A Job template for kube-bench is in `./exams/cks-simulation3/templates/kube-bench-job.yaml`.
It runs on the control-plane node `cks-dojo`.

1. Run the Job in the `default` namespace and save the kube-bench output to
   `./exam/course/2/kube-bench.txt`.
2. The report has failed checks for the profiling endpoint of
   kube-controller-manager and kube-scheduler. Fix both on the control-plane
   node (`minikube ssh -p cks-dojo -n cks-dojo`). Do not change the
   kube-apiserver.
3. Wait until both Pods are `Ready` again in `kube-system`.

---

## Question 3 | Access the API Server with curl | 7 points

|                     |                                                      |
| ------------------- | ---------------------------------------------------- |
| **Points**          | 7                                                    |
| **CKS Domain**      | Cluster Setup                                        |
| **CKS Weight**      | 15%                                                  |
| **Namespace**       | `api-lab`                                            |
| **Resources**       | ServiceAccount `inventory`                           |
| **Files to create** | `./exam/course/3/token`, `./exam/course/3/ca.crt`, `./exam/course/3/pods.json`, `./exam/course/3/curl.sh` |

### Task

The ServiceAccount `inventory` in `api-lab` may list Pods in its namespace. You
call the API server with `curl`, not with `kubectl`.

1. Create a token for `inventory` that is valid for 1 hour. Save only the token
   to `./exam/course/3/token`.
2. Save the CA certificate of the cluster to `./exam/course/3/ca.crt`.
3. With `curl`, the token and the CA certificate, list the Pods of `api-lab`
   through the API server. Take the server URL from your kubeconfig. Do not
   turn off the certificate check. Save the JSON response to
   `./exam/course/3/pods.json` and the `curl` command to
   `./exam/course/3/curl.sh`.

---
