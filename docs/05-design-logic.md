# 05 - Design Logic

This chapter explains *why* kagent 1.0 is shaped the way it is. Understanding the reasoning makes the
operational behavior predictable and helps you decide where your own platform conventions should sit.

## Principle 1: Separate behavior from runtime policy

```mermaid
flowchart LR
    subgraph author["Agent author owns"]
        AT[AgentTemplate<br/>prompt, model, tools, skills, subagents]
    end
    subgraph platform["Platform team owns"]
        H[Harness<br/>runtime, image, WorkerPool, snapshots,<br/>memory, compaction]
        WP[WorkerPool<br/>sandbox class, capacity]
    end
    subgraph security["Security team owns"]
        EP[EgressPolicy<br/>origins, injected credentials]
    end
    AG[Agent<br/>binding + status] --> AT
    AG --> H --> WP
    AG --> EP
```

The 0.x Agent mixed prompt, tools, deployment spec, and runtime details in one object. That made it impossible
to delegate authoring without delegating runtime control. 1.0 splits it:

| Concern | Resource | Why it is separate |
| --- | --- | --- |
| What the agent does | `AgentTemplate` | Portable across runtimes and namespaces; reviewable like code; no runtime status |
| How it may run | `Harness` | Runtime choice, images, sandbox class, snapshot location, memory are platform decisions with cost and security impact |
| What it may reach | `EgressPolicy` | Network grants are task-specific; two Agents can share a template but have different access |
| The binding | `Agent` | The only object with readiness status; one template plus one Harness, both namespace-local |

A Harness cannot be embedded in an Agent. This is intentional: it lets RBAC grant `create` on Agents and
AgentTemplates to application teams while keeping Harnesses and WorkerPools platform-owned.

## Principle 2: Compile, do not interpret

The controller compiles an Agent into an **immutable, digest-addressed revision** that contains everything the
runtime needs: workload image (digest-pinned), compiled runtime configuration, Agent Card, CPU and memory
limits, snapshot location, inferred egress, and provenance.

Benefits:

- **Reproducibility.** A Session always runs exactly the revision it was created on.
- **Safe rollout.** Edits never mutate running conversations. New Sessions pick up the latest successful
  revision; failures keep the previous one serving.
- **Cheap starts.** Each revision gets a golden snapshot. New Sessions restore from it instead of booting.
- **Auditability.** The revision records what was compiled from which inputs, without secret values.

What participates in revision identity: template contents, Harness fields, WorkerPool sandbox class, runtime
CPU and memory defaults, bootstrap URL, inferred credential bindings (Secret names and keys, not values),
command and args. What does not: Secret values (rotated by the gateway within about five minutes without
recompiling) and explicit EgressPolicy grants (applied live to running Actors).

## Principle 3: A conversation is a process, not a request

Most agent platforms run a long-lived service that multiplexes conversations in memory. kagent instead gives
each Session its own Actor: a sandboxed process with a private durable directory (`/data`) holding session
state, scratch files, and runtime artifacts.

| Property | Shared service model | kagent Session-as-Actor model |
| --- | --- | --- |
| Isolation between conversations | Process-level at best | Sandbox per conversation (gVisor or microVM) |
| Filesystem for tools and code | Shared or none | Private, durable across suspend and resume |
| Idle cost | Pods stay up | Suspended to snapshot; Worker slot released |
| Blast radius of prompt injection | Whole service | One Session's sandbox and its egress grant |
| Forking and replay | Application-specific | Checkpoint and fork are platform primitives |

The trade-off is resume latency on the next message and snapshot storage cost.

## Principle 4: Deny by default, infer the minimum

An Actor can reach nothing except:

1. Origins inferred from its configuration: the model endpoint, bound MCP servers, artifact sources for skills,
   telemetry endpoints, and the kagent control plane.
2. Origins granted by `EgressPolicy` resources the Agent selects.

DNS answers are filtered to the same allowlist. Credentials for any of these are injected by the Substrate
egress gateway, so the sandbox only ever holds inert placeholders. Prompt injection can make an agent misuse
tools it legitimately has, but it cannot exfiltrate the model key or reach arbitrary hosts.

## Principle 5: Kubernetes for intent, PostgreSQL for runtime state

Kubernetes is excellent for declarative, slowly changing configuration and poor for high-churn runtime state.
kagent stores Sessions, tasks, events, shares, and checkpoints in PostgreSQL behind gRPC, A2A, and MCP APIs.
`Session` is deliberately not a CRD. This keeps etcd small and allows transactional invariants (task
admission, checkpoint reservations, idempotent request IDs) that CRDs cannot express.

## Principle 6: Protocols over proprietary APIs

- Agents are invoked over **A2A**, so any A2A client or agent framework can call them.
- Tools are consumed over **MCP**, so any MCP server is a tool source.
- kagent itself is an **MCP server**, so assistants and IDEs can drive kagent Sessions and Sandboxes.
- Human-in-the-loop is an **A2A extension** (`https://kagent.dev/extensions/hitl/v1`), not a private RPC.
- Telemetry follows **OpenTelemetry GenAI semantic conventions**.

## Principle 7: Explicit, idempotent lifecycle operations

Session and Sandbox lifecycle calls persist intent first, execute one bounded attempt (at most two minutes), and
return. Clients retry the same mutation with the same request ID to continue. Execution claims prevent two
replicas from issuing the same backend work; operation IDs prevent stale completions from overwriting newer
state. There is no hidden background "reconcile forever" loop for explicit operations, which makes failure
behavior observable and bounded.

## Architecture decision summary

| Decision | Chosen | Alternatives rejected | Rationale |
| --- | --- | --- | --- |
| Agent execution unit | Actor per Session on shared Workers | Pod per agent (0.x), Pod per session | Idle agents dominate; pod-per-agent wastes capacity and cannot isolate conversations |
| Isolation | gVisor default, microVM optional | Plain containers, Kata for everything | gVisor gives a user-space kernel without KVM; microVM available where hardware allows |
| Config delivery | Bootstrap bundle fetched once by the golden Actor | Environment variables, ConfigMap mounts | Substrate env limits (32 vars, 32 KiB each); immutable bundle tied to revision |
| Credential handling | Gateway header substitution | Secrets mounted into Pods | Secrets never enter the sandbox |
| Runtime state | PostgreSQL | CRDs, Redis | Transactions, history, idempotency |
| Runtime choice | Pluggable compilers (kagent, Codex, Claude, BYO) | Single framework | Teams standardize on the platform without standardizing on one agent framework |

Next: [06 - Agent Substrate](06-agent-substrate.md).
