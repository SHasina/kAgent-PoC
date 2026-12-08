# 07 - Sandboxes and SandboxAgent

"Sandbox" means three different things in the kagent ecosystem. Keeping them apart avoids most confusion.

| Term | What it is | Status |
| --- | --- | --- |
| **Sandboxed agent execution** | Every kagent 1.0 Session runs as an Actor inside a gVisor or microVM sandbox | Default and only mode in 1.0 |
| **Standalone Sandbox** (`SandboxTemplate` -> `Sandbox`) | An owner-scoped scratch environment with process and file APIs, created by users or agents | New in 1.0 |
| **`SandboxAgent`** (`kagent.dev/v1alpha2`) | 0.10 resource that ran a declarative agent on Agent Substrate instead of a Deployment | Legacy, superseded by 1.0 |

A fourth, related project is [kubernetes-sigs/agent-sandbox](https://agent-sandbox.sigs.k8s.io/), compared at
the end of this chapter.

## Isolation technologies

Substrate selects the sandbox runtime from the WorkerPool's `spec.sandboxClasses[]`:

| Class | SandboxConfig | Mechanism | Requirements | Trade-off |
| --- | --- | --- | --- | --- |
| `gvisor` (default) | `gvisor-default` | gVisor `runsc`: a user-space kernel intercepts syscalls | Any Linux node | No hardware virtualization needed; some syscall and I/O overhead |
| `microvm` | `microvm` | Cloud Hypervisor microVM with a Kata Containers guest kernel | KVM on nodes (nested KVM on VMs), runtime assets staged, atelet device plugin | Strongest separation from the host kernel; heavier footprint |

Both support suspend and resume. Selecting `microvm` on a WorkerPool does not install the prerequisites; the
operator must provision KVM-capable nodes and the SandboxConfig. Changing a pool's class changes the revision
digest for agents on that pool.

```yaml
# Helm values for a microVM pool (kagent chart)
substrateWorkerPool:
  create: true
  name: kagent-microvm
  sandboxClass: microvm
  workerImage: ghcr.io/kagent-dev/substrate/ateworker-microvm:v1.0.0
```

In kind, the upstream setup script supports `KIND_SANDBOX_CLASS=microvm`, which mounts `/dev/kvm` into the node
after verifying that `KVM_CREATE_VM` succeeds. Most laptops running Docker Desktop do not expose nested KVM, so
the PoC uses gVisor.

## Sandboxed agent execution (1.0)

Nothing needs to be enabled: every Agent's Sessions run in Actors. What an Actor gets:

| Resource | Detail |
| --- | --- |
| Durable directory | `/data`, preserved across suspend and resume through `VOLUMES` snapshots; session database at `/data/sessions.db`; bootstrap bundle at `/data/kagent/bootstrap/bundle.pb` |
| Identity | A SPIFFE identity and Actor JWT minted by Substrate; TaskStore calls require it |
| Network | Egress only to inferred and granted origins, through the egress gateway; filtered DNS |
| Trust | The egress interception CA projected at `/run/kagent/egress/trust-bundle.pem` with CA environment variables set for common SDKs |
| Limits | `config.runtimeDefaults.cpu` and `.memory` (default 1 CPU, 1 GiB) |
| Built-in tools | The kagent ADK provides bash, file search, and `ask_user` built-ins inside the sandbox (each can be disabled under `config.runtimeDefaults.builtinTools`) |

## Standalone Sandboxes (1.0)

A standalone Sandbox is a scratch environment for running commands and working with files, independent of any
conversation. A user can create one directly, or an agent can create one through kagent's MCP endpoint. The
Sandbox's lifetime is independent of the Session that created it.

```mermaid
flowchart LR
    T[SandboxTemplate<br/>digest-pinned tools image] --> P[Prepared revision<br/>+ golden snapshot]
    U[User via CLI / gRPC] --> SVC[Sandbox service]
    AG[Agent via MCP tools] --> SVC
    SVC --> S[Sandbox<br/>owner-scoped, TTL]
    P --> S
    S --> A[Actor<br/>guest binary + tools image<br/>/data/workspace]
```

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: SandboxTemplate
metadata:
  name: python-tools
  namespace: kagent
spec:
  workload:
    image: docker.io/library/python@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7  # python:3.13-slim; must be digest-pinned
  env:
    - name: LANG
      value: C.UTF-8
  substrate:
    workerPoolRef:
      name: kagent-default
    snapshotPolicy:
      location: s3://ate-snapshots/kagent/sandboxes/
  egressPolicyRefs:
    - name: pypi                                          # sandboxes have no egress by default
```

Operational facts:

- The template has no command: kagent injects its guest binary (`config.sandboxes.guestImage`, a digest-pinned
  image) as the entrypoint. The tools image provides installed programs.
- Defaults: 1 CPU, 1 GiB, one-hour TTL, 24-hour maximum TTL. Activity does not extend expiry.
- The guest creates `/data/workspace` and stores process output under `/data/guest-logs`.
- Suspend stops running processes; resume restores files only. Commands are not replayed.
- Create requires a stable request ID; retries with the same ID return the same Sandbox.

CLI:

```bash
kagent sandbox templates -n kagent
kagent sandbox create python-tools --request-id "$(uuidgen)" -n kagent
kagent sandbox exec <id> -n kagent -- python3 -c 'print(2**64)'
kagent sandbox upload <id> ./data.csv /data/workspace/data.csv -n kagent
kagent sandbox download <id> /data/workspace/report.txt ./report.txt -n kagent
kagent sandbox delete <id> -n kagent
```

Agents use the same service through kagent's MCP endpoint, which also publishes `sandbox-task` and
`sandbox-recovery` prompts describing how to stage inputs, execute, verify, and clean up.

## SandboxAgent (0.10, legacy)

In the 0.x line, a regular `Agent` ran as a Kubernetes Deployment. kagent 0.10 introduced `SandboxAgent`, a
separate resource with the same spec as `Agent` plus optional `spec.substrate` settings, which the controller
ran on Agent Substrate instead of as a Deployment. It required an `AgentHarness` referencing a WorkerPool and
external object storage for snapshots. Skills were not supported on SandboxAgents.

```yaml
# kagent 0.10 only. Not served by kagent 1.0.
apiVersion: kagent.dev/v1alpha2
kind: SandboxAgent
metadata:
  name: k8s-sandboxed
  namespace: kagent
spec:
  type: Declarative
  description: Kubernetes agent running on Agent Substrate
  declarative:
    modelConfig: default-model-config
    systemMessage: You are a Kubernetes assistant.
```

kagent 1.0 removed the distinction: every Agent is sandboxed. The mapping is:

| 0.10 | 1.0 |
| --- | --- |
| `Agent` (Deployment) | `Agent` + `AgentTemplate` + `Harness` (Actor per Session) |
| `SandboxAgent` | `Agent` + `AgentTemplate` + `Harness` (the same thing) |
| `AgentHarness` with `spec.substrate` | `Harness` with `spec.substrate.workerPoolRef` and `snapshotPolicy` |

## Comparison with kubernetes-sigs/agent-sandbox

| Dimension | kagent 1.0 + Agent Substrate | kubernetes-sigs/agent-sandbox |
| --- | --- | --- |
| Scope | Full agent platform: config compilation, sessions, A2A, MCP, HITL, telemetry | A primitive: an isolated, stateful, singleton workload |
| Unit | Actor multiplexed onto shared Worker Pods | One long-lived Pod per sandbox with stable identity and storage |
| Idle behavior | Suspended to snapshot, slot freed | Pod persists (pause and resume supported, still Pod-scoped) |
| Density | Many Actors per Pod (10x to 30x claimed) | One sandbox per Pod |
| Isolation | gVisor or microVM per Actor | RuntimeClass of the Pod (gVisor, Kata, and so on) |
| Best for | Many conversational or task agents with bursty usage | A few long-running dev environments or agent runtimes that need a Pod-shaped identity |

They are complementary. A platform can use agent-sandbox for persistent developer workspaces and kagent for
fleet-scale agents.

Next: [08 - Orchestration](08-orchestration.md).
