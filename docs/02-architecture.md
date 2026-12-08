# 02 - Architecture

kagent 1.0 is two cooperating systems:

- **kagent** decides *what* an agent does: configuration, compilation, sessions, authorization, A2A and MCP
  APIs, durable task history.
- **Agent Substrate** decides *where and how* it runs: Actors, Workers, sandboxes, snapshots, private
  networking, egress policy, and credential injection.

Kubernetes stores desired configuration. PostgreSQL stores runtime identity, A2A history, and lifecycle state.
Substrate Actors run the agent processes.

## Component view

```mermaid
flowchart TB
    subgraph clients["Clients"]
        CLI[kagent CLI / TUI]
        UIW[kagent UI]
        A2AC[A2A clients<br/>other agents, apps]
        MCPC[MCP clients<br/>IDEs, assistants]
    end

    subgraph kagent["kagent namespace"]
        direction TB
        subgraph ctrl["kagent controller process"]
            REC[Reconcilers<br/>Agent, SandboxTemplate, RemoteMCPServer, ModelProviderConfig]
            TR[Translator / harness compilers<br/>kagent, codex, claude, byo]
            GW[Public A2A gateway<br/>/agents/ns/name]
            API[gRPC / gRPC-Web API<br/>Sessions, Sandboxes, checkpoints]
            MCPS[MCP endpoint /mcp]
            TS[Private TaskStore + Memory gRPC]
            BOOT[Bootstrap service]
            LW[Session lifecycle and expiry workers]
        end
        PG[(PostgreSQL<br/>schema kagent)]
        TOOLS[kagent-tools<br/>RemoteMCPServer]
        UI[UI deployment]
        WP[WorkerPool Workers<br/>ateworker-gvisor pods]
    end

    subgraph ate["ate-system namespace (Substrate)"]
        ATEAPI[ate-api<br/>ActorTemplates, Actors, snapshots]
        ROUTER[atenet router<br/>mTLS actor ingress]
        EGW[Egress gateway + credential provider]
        ATELET[atelet DaemonSet<br/>node agent, image cache]
        OBJ[(Object store<br/>RustFS / S3 / GCS)]
        SPG[(PostgreSQL<br/>schema substrate)]
    end

    K8S[(Kubernetes API<br/>api.kagent.dev/v1alpha3)]

    CLI --> API
    UIW --> UI --> API
    A2AC --> GW
    MCPC --> MCPS
    K8S --> REC --> TR
    TR --> ATEAPI
    REC --> PG
    API --> PG
    GW --> ROUTER --> WP
    WP --> TS --> PG
    WP --> BOOT
    WP --> EGW
    EGW --> TOOLS
    EGW --> LLM[(LLM provider)]
    ATEAPI --> SPG
    ATEAPI --> ATELET --> WP
    WP --> OBJ
    LW --> ATEAPI
```

### kagent controller

A single Go binary hosting several roles:

| Role | Responsibility |
| --- | --- |
| Reconcilers | Watch `Agent`, `Harness`, `AgentTemplate`, `ModelConfig`, `RemoteMCPServer`, `EgressPolicy`, `SandboxTemplate` and WorkerPools through KRT collections; recompute desired revisions when any dependency changes |
| Translator | Resolve the template tree and references, then hand explicit inputs to the harness compiler registered for the selected runtime type |
| Substrate adapter | Apply compiled revisions as Substrate `ActorTemplate`s, create and delete Actors, manage snapshot tags |
| Public A2A gateway | Expose each Agent at `/agents/{namespace}/{name}` (HTTP) or tenant `namespace/name` (gRPC); authorize callers; map A2A context IDs to Sessions |
| gRPC API | Sessions, sharing, checkpoints, forks, Sandboxes, scheduled runs, control-plane reads (also used by the CLI and UI) |
| MCP endpoint | Stateless Streamable HTTP endpoint at `/mcp` on port 8083 for listing and invoking Sessions and managing Sandboxes |
| TaskStore and Memory | Private gRPC services the runtimes call, authenticated with Actor JWTs injected by Substrate egress |
| Bootstrap service | Serves each revision's immutable configuration bundle to the golden runtime |
| Lifecycle workers | Suspend idle Actors, expire idle Sessions (7 days default), expire Sandboxes |

### Agent Substrate

| Component | Responsibility |
| --- | --- |
| `ate-api` | Control plane for ActorTemplates, Actors, snapshots, tags, atespaces; placement decisions |
| `atelet` | Per-node agent (separate `substrate-atelet` release) managing sandboxes, image cache, snapshot upload and restore |
| WorkerPool / Workers | Pre-provisioned Pods (`ateworker-gvisor` or `ateworker-microvm`) that host many Actors each |
| `atenet` router | mTLS ingress to Actors; only allowlisted SPIFFE identities (the kagent controller) may route traffic |
| Egress gateway | HTTPS-intercepting gateway enforcing per-Actor egress rules, DNS filtering, and header credential substitution |
| Credential provider | Fetches Kubernetes Secrets referenced by egress bindings, subject to atespace-to-namespace grants |
| Object store | Snapshot storage (bundled RustFS for development; S3 or GCS in production) |

### Data ownership

| Data | Where | Notes |
| --- | --- | --- |
| Desired configuration | Kubernetes API | `api.kagent.dev/v1alpha3` resources |
| Prepared revisions and bootstrap bundles | PostgreSQL (`kagent` schema) | Immutable; bundles limited to 256 KiB |
| Sessions, shares, A2A contexts, tasks, events | PostgreSQL (`kagent` schema) | Append-only event log is authoritative |
| Checkpoints | PostgreSQL plus Substrate snapshot tags | Survive Session expiry |
| Actor state, snapshots | Substrate (PostgreSQL `substrate` schema plus object store) | Durable directory mounted at `/data` |

kagent and Substrate share one PostgreSQL database with separate schemas and separate login identities, and
authenticate with Kubernetes Pod Certificates instead of passwords.

## Configuration path: from YAML to a ready Agent

```mermaid
flowchart TD
    A[Agent] --> T[template: inline or ref]
    A --> H[harnessRef]
    T --> RESOLVE[Resolve template tree and references<br/>ModelConfig, RemoteMCPServer, subagent templates, ConfigMaps]
    H --> RESOLVE
    RESOLVE --> INPUTS[Build explicit, harness-independent inputs]
    INPUTS --> REG{Runtime type}
    REG --> K[kagent compiler]
    REG --> X[Codex compiler]
    REG --> C[Claude compiler]
    REG --> B[BYO compiler]
    K & X & C & B --> POOL[Resolve WorkerPool sandbox class<br/>apply runtime CPU and memory defaults]
    POOL --> REV[Immutable revision + digest<br/>workload, config, Agent Card, egress, provenance]
    REV --> ATE[Substrate ActorTemplate]
    ATE --> BUNDLE[Persist revision and bootstrap bundle]
    BUNDLE --> GOLDEN[Golden Actor boots, fetches bundle,<br/>writes /data/kagent/bootstrap/bundle.pb]
    GOLDEN --> SNAP[Golden snapshot ready]
    SNAP --> LATEST[Agent.status.latestSuccessfulRevision advances]
    RESOLVE -- error --> STATUS[Agent status conditions]
    ATE -- error --> STATUS
```

Important consequences:

- **A golden snapshot is the template for every Session.** New Sessions and forks start from it, so Session
  creation does not pay model-runtime boot cost.
- **Failed edits are safe.** If a new revision fails to compile or prepare, the previous successful revision
  keeps serving new Sessions; existing Sessions stay pinned to their revision.
- **Status is the contract.** `Agent.status` carries `Accepted`, `ResolvedRefs`, `Compatible`,
  `EgressPoliciesApplied`, and `Ready` conditions, plus `desiredRevision`, `latestSuccessfulRevision`, and
  `workloadImage`.

## Request path: from a message to an answer

```mermaid
sequenceDiagram
    autonumber
    participant C as Client (CLI, UI, A2A)
    participant G as A2A gateway
    participant S as Session service
    participant DB as PostgreSQL
    participant R as atenet router
    participant A as Actor (gVisor)
    participant E as Egress gateway
    participant M as LLM / MCP servers

    C->>G: message/send (no contextId)
    G->>S: authorize, create Session, reserve dispatch
    S->>DB: session row pinned to latest successful revision
    G->>R: forward over mTLS (controller SPIFFE ID)
    R->>A: resume Actor from snapshot onto a Worker
    A->>DB: TaskStore.CreateTask (via egress, Actor JWT)
    loop model and tool steps
        A->>E: model call with placeholder key
        E->>M: real key injected, policy enforced
        A->>E: MCP tools/call
        E->>M: allowed origin only
        A->>DB: TaskStore.UpdateTask (versioned)
    end
    A->>DB: final task state after native cleanup
    G-->>C: streamed events and final result
    Note over S,A: Lifecycle worker suspends the idle Actor<br/>to a VOLUMES snapshot and frees the Worker slot
```

`Session.id` is the A2A `contextId`. Sending with that context continues the conversation; Substrate ingress
resumes the suspended Actor transparently.

## Public surfaces

| Surface | Used for |
| --- | --- |
| Kubernetes API | Authoring Agents, Harnesses, AgentTemplates, SandboxTemplates, models, MCP servers, egress policies |
| gRPC / gRPC-Web (`kagent.api.v1`) | Sessions, sharing, checkpoints, forks, Sandboxes, scheduled runs |
| A2A (HTTP JSON-RPC and gRPC) | Invoking agents and managing durable tasks and streams |
| MCP (`/mcp`) | Discovering and invoking Sessions, checkpoint and fork, creating and using standalone Sandboxes |

## What is not implemented in 1.0

From the upstream architecture notes, the following are explicitly deferred: dedicated (independently deployed)
subagent bindings via `agentRef`, policy-enforced public cross-Session delegation, checkpoint sharing, and
multi-replica A2A gateway coordination. Plan production topologies accordingly (see
[11 - When to use kagent](11-when-to-use.md)).

Next: [03 - Installation and setup](03-installation.md).
