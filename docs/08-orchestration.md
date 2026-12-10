# 08 - Orchestration

Orchestration in kagent operates at three levels:

1. **Platform orchestration**: how the control plane turns resources into running, suspended, and resumed
   Actors (covered in [02](02-architecture.md) and [06](06-agent-substrate.md)).
2. **Interaction orchestration**: Sessions, tasks, streaming, human-in-the-loop, checkpoints, and forks.
3. **Agent orchestration**: how agents compose tools, subagents, and other agents.

## Sessions and tasks

```mermaid
flowchart LR
    AG[Agent] -->|latest successful revision| S1[Session A<br/>contextId = Session.id]
    AG --> S2[Session B]
    S1 --> T1[Task 1: completed]
    S1 --> T2[Task 2: input-required]
    S1 --> T3[Task 3: working]
```

| Concept | Behavior |
| --- | --- |
| Session | One conversation, pinned to one revision, backed by one Actor. Created explicitly (CLI, gRPC) or implicitly by an A2A send with no `contextId` |
| Task | One A2A unit of work inside a Session, with durable, versioned event history |
| Continuation | Send with the Session's `contextId` (or a `taskId`) to continue |
| Idle suspension | After a task completes or waits for input, the Actor is suspended; the Session stays `READY` |
| Expiry | Sessions with no task activity for `config.sessions.idleTtl` (7 days default) are deleted; running tasks never expire |
| Sharing | A Session can be shared with other users; a share cannot create new conversations |
| Deletion | `kagent agent session delete <id>` fails while turns are active unless `--force` |
| Push notifications | A2A push callbacks can be registered per task (`kagent agent invoke --push-url ...`) |
| Scheduled runs | The gRPC API supports scheduled runs that target an Agent on a schedule |

## Human-in-the-loop

kagent implements HITL as an A2A extension (`https://kagent.dev/extensions/hitl/v1`):

```mermaid
sequenceDiagram
    participant U as User / client
    participant G as A2A gateway
    participant A as Actor
    U->>G: "Record an incident note for checkout"
    G->>A: dispatch
    A->>A: model wants record_incident_note (requireApproval)
    A-->>G: status input-required + tool_approval_request
    G->>G: persist event, Actor suspended at exact boundary
    G-->>U: approval request (tool name, args)
    U->>G: tool_approval_response {approved: true}
    G->>A: resume Actor, continue same task
    A->>A: execute tool, continue loop
    A-->>G: completed
```

Two request kinds exist:

- **Tool approval**: triggered by `requireApproval: true` on an MCP tool binding. Each pending call is approved or
  rejected individually, optionally with a reason that is passed back to the model.
- **Ask user**: the built-in `ask_user` tool (Go and Python ADKs) lets the model ask clarifying questions.
  Disable globally with `config.runtimeDefaults.builtinTools.disableAskUser`.

Waiting tasks are suspended with a durable snapshot, so a pending approval costs no compute. They still count
toward the Session idle TTL.

## Checkpoints and forks

A checkpoint is a named, immutable restart boundary: a copy of a suspended Actor's snapshot (an
ActorSnapshotTag) plus the history cutoff in PostgreSQL. A fork creates a new Session, with new context and
history IDs, starting from that checkpoint.

Use cases:

- Branching an investigation: try two remediation hypotheses from the same state.
- Golden starting points: prepare a Session with context loaded, checkpoint it, fork per user.
- Reproducing a failure: fork from the checkpoint before the bad step.

Constraints: only terminal boundaries are checkpointable (not `input-required`), the snapshot must be ready
(`FailedPrecondition` until then), and checkpoints outlive the Session's expiry, so define a retention policy.

## Composing agents

### Tools over MCP

Each `tools[].mcp` binding references a RemoteMCPServer and optionally an allowlist of tool names. The Go ADK
discovers tools at invocation preparation, not at startup, so a slow or broken tool server does not block
resume. If discovery fails, that server's toolset is hidden for the current execution and retried on the next;
healthy servers remain available.

### Shared (in-process) subagents

`tools[].subAgent.templateRef` compiles another AgentTemplate into the same Actor as a native subagent. The
parent's model decides when to delegate. Subagents share the parent's Harness, session store, and network grant.

In the kagent Go ADK runtime, a shared subagent becomes an ADK sub-agent, and delegation is a **transfer of
control** (`transfer_to_agent`), not a function call that returns a value. The child keeps the conversation
until it transfers back to its parent (or to another agent in the tree). Two design consequences follow:

- The child's prompt must say when to hand control back; otherwise its reply ends the turn and the parent's
  remaining steps (for example a runbook lookup or an approval-gated write) never run.
- The next user message in the session is routed to whichever agent last held control.

The Codex and Claude harnesses map shared subagents to their own native subagent mechanisms, which have their
own semantics.

```mermaid
flowchart TB
    subgraph actor["One Actor (one Session)"]
        P[sre-triage<br/>root agent] -->|transfer_to_agent| C[log_analyst<br/>shared subagent]
        C -->|transfer back| P
        P --> T1[MCP: kagent-tool-server]
        P --> T2[MCP: runbook-mcp]
        C --> T3[MCP: kagent-tool-server<br/>logs and events only]
    end
```

This is the right pattern for decomposing a task into specialist prompts with narrower tool lists, while
keeping one conversation and one audit trail.

### Remote agents over A2A

The Go and Python ADKs include a remote A2A tool that calls an already-addressable A2A agent and preserves the
child's task and context IDs, including nested `input-required` continuation. Every kagent Agent is addressable
at `/agents/{namespace}/{name}`, and so are external A2A agents.

Not yet available in 1.0: dedicated `agentRef` subagent bindings (an independently configured Agent with its
own Harness and Session invoked as a tool) and gateway-enforced cross-Session delegation with scoped credentials
and lineage limits. Until then, use shared subagents for composition inside a trust boundary and treat remote
A2A calls as calls to an external service.

### kagent as a tool for other systems

kagent's MCP endpoint (`/mcp`, port 8083) exposes tools to list and invoke Sessions, checkpoint and fork, and
manage Sandboxes. MCP clients receive streaming updates from the same durable A2A task, and the MCP Tasks
extension maps onto A2A tasks (including `input-required` continuation). This lets an IDE assistant or another
orchestrator delegate work to governed kagent agents.

## Orchestration patterns

| Pattern | Implementation in kagent 1.0 |
| --- | --- |
| Router and specialists | Root AgentTemplate with several `subAgent` tools, each with a narrow tool allowlist |
| Plan, approve, act | Read tools free, mutating tools behind `requireApproval: true` |
| Scheduled checks | Scheduled runs targeting an Agent; results stored as tasks in a Session |
| Event-driven triage | An external controller (Alertmanager webhook receiver, Argo Events) sends A2A messages to `/agents/ns/name` with push callbacks |
| Branch and compare | Checkpoint, then fork twice and compare outcomes |
| Code execution | Agent creates a standalone Sandbox through MCP, runs code, retrieves artifacts, deletes it |
| Cross-framework | BYO Harness running a LangGraph or CrewAI agent, invoked over A2A like any other agent |

Next: [09 - Security model](09-security.md).
