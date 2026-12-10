# 13 - Troubleshooting

Organized by symptom. Start every investigation with `poc/scripts/verify.sh`, which prints the state of every
layer.

## Installation

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `kagent install` fails waiting for pod-certificate or Substrate pods | Cluster lacks `PodCertificateRequest` / `ClusterTrustBundle*` gates or `certificates.k8s.io/v1beta1` | Recreate the kind cluster with `poc/kind/kind-config.yaml` and `kindest/node:v1.35.0` |
| `kagent install` fails with `resource Deployment/ate-system/... not ready`; Helm release `failed` while its Pods later run | Image pulls and startup exceeded the install timeout, usually because Docker is short on memory | Give Docker at least 8 GiB (WSL2: `.wslconfig`), then re-run `kagent install`; it resumes |
| `kagent-controller`, `kube-scheduler`, and `kube-controller-manager` restart repeatedly; logs show `leader election lost` | etcd is slow on the node's disk (`kubectl -n kube-system logs etcd-<node> \| grep "took too long"`) | Recreate the kind cluster with `poc/kind/kind-config.yaml`, which keeps etcd data on tmpfs |
| `kagent invoke` fails with `EOF` / `received prior goaway`; controller log ends with `leader election lost` | Controller missed its lease renewal on a CPU-saturated node and restarted mid-turn | Set `config.kubernetes.leaderElection: false` (already in `poc/config/kagent-values.yaml`) for a single-replica controller, re-run `kagent install` |
| Many `Unhealthy ... context deadline exceeded` events in every namespace | Node CPU or memory starvation | Increase Docker resources; close other applications |
| No `default-model-config` after install | The kagent release was never installed because an earlier step failed | `helm list -A`; fix the failed release cause and re-run `kagent install` |
| `OPENAI_API_KEY is not set` | Default provider is OpenAI | Export the key, or pass `--provider Anthropic` with `ANTHROPIC_API_KEY` |
| `installation requires a released version of kagent` | Development CLI build | Install a released CLI (`get-kagent --version v1.0.1`) |
| Postgres image pull fails | Docker Hub rate limiting | Set `install.bundledPostgresImage` in the CLI config to a mirror |
| atelet DaemonSet not ready on Docker Desktop | gVisor cannot run under the host kernel configuration | Run the lab in WSL2 or a Linux VM with enough resources (4 CPUs, 8 GiB) |
| Worker Pods `Pending` | Not enough node CPU or memory | Increase Docker resources; reduce `substrateWorkerPool.replicas` |

## Agent preparation

| Status reason | Meaning | Fix |
| --- | --- | --- |
| `ResolvedRefs=False` | Missing template, Harness, ModelConfig, RemoteMCPServer, or ConfigMap; or cross-namespace reference not allowed | Create the object in the Agent's namespace or set `allowedNamespaces` on the target |
| `Compatible=False` | Managed runtime without a ModelConfig; env value too large; invalid workload image | Fix the template or Harness |
| `WorkerPoolNotFound` | Harness references a pool not in the Agent's namespace | Agents in other namespaces need their own Harness and pool |
| `RevisionInvalid` | Unsupported sandbox class on the pool | Use `gvisor` or provision microVM prerequisites |
| `ActorTemplateRetrying` with `could not pull image` | Golden Actor cannot pull its image | Registry access from Substrate workers; image digest exists |
| `RuntimePreparationFailed` | Substrate or database unavailable | `kubectl get pods -n ate-system`; controller logs |
| `EgressPoliciesApplied=False` | Missing or conflicting EgressPolicy | Fix the policy; compilation is not blocked |

## Conversations

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Turn fails with `429` / `RESOURCE_EXHAUSTED` (Gemini) or `rate_limit` | Provider per-minute quota exceeded, common on free tiers | Wait a minute and resend the task in the same session; use a paid tier or a model with higher limits |
| Model not found | Default model name not available to your key | `kubectl -n kagent patch modelconfigs.api.kagent.dev default-model-config --type merge -p '{"spec":{"model":"<name>"}}'` |
| Model call fails, DNS or connection errors | Custom model `baseUrl` uses a short name or IP | Use a full DNS name |
| Tool server tools not offered to the model | MCP discovery failed for this execution; URL unreachable; tool names in allowlist do not exist | Check `status.discoveredTools`; `kubectl -n poc-tools logs deploy/runbook-mcp`; correct names |
| Turn fails with `failed to save task state: permission denied`; controller logs show `connection refused` to `kagent-postgresql` | Bundled PostgreSQL restarted by its 1-second liveness probe on a slow disk | `kubectl -n kagent patch deploy kagent-postgresql --type strategic --patch-file poc/config/postgres-probes-patch.json`, then start a new session |
| Turn ends with only a subagent's answer; parent steps (runbook, approval) never run | Go ADK subagents take over the conversation via `transfer_to_agent` and did not transfer back | Instruct the child in its prompt to hand control back to its parent; start a new session |
| `TaskNotFound` when continuing | Session expired or belongs to another user | Start a new conversation |
| Delete fails with active turns | Turn still running or waiting cleanup | `kagent agent session delete <id> --force` |
| Approval prompt not shown | Client does not implement the HITL extension | Use the kagent UI or CLI |
| Responses slow after long idle | Resume from snapshot plus MCP discovery | Expected; measure resume latency separately from model latency |

## Useful commands

```bash
kubectl get agents,agenttemplates,harnesses,modelconfigs,remotemcpservers,egresspolicies,sandboxtemplates -n kagent
kubectl describe agent <name> -n kagent
kubectl logs -n kagent deploy/kagent-controller --since=10m
kubectl get workerpools.ate.dev -A
kubectl get pods -n ate-system
kubectl logs -n ate-system ds/atelet --since=10m
kagent bug-report
```
