# 01 - Concepts

This chapter establishes the vocabulary used throughout the guide. If you already run agents in production,
skim the [resource model](#the-kagent-resource-model) and move on to [02 - Architecture](02-architecture.md).

## What an AI agent is, operationally

An agent is a loop:

1. Receive a task (a user message, an event, a scheduled trigger).
2. Ask a large language model (LLM) what to do next, giving it a system prompt, the conversation so far, and a
   list of tools it may call.
3. If the model asks for a tool call, execute it and feed the result back.
4. Repeat until the model produces a final answer or a human must intervene.

From a platform perspective, the interesting parts are not the loop itself (many SDKs implement it) but
everything around it:

| Concern | Question a platform must answer |
| --- | --- |
| Configuration | Where are model, prompt, and tool bindings declared, versioned, and reviewed? |
| Execution | Where does the loop run, with what isolation, and what does it cost while idle? |
| State | Where do conversation history, task state, and scratch files live, and for how long? |
| Tool access | How are tools discovered, authorized, and audited? |
| Network | What can the agent reach, and with which credentials? |
| Identity | Who is calling the agent, and who is the agent when it calls something else? |
| Observability | How do you trace a single answer back to model calls, tool calls, and tokens spent? |

kagent answers these questions using Kubernetes as the declarative control plane.

## Building blocks kagent relies on

### Model Context Protocol (MCP)

MCP is an open protocol through which an agent discovers and calls tools exposed by a separate server. A tool
server advertises tools (name, description, JSON schema of arguments); the agent runtime lists them, filters
them, and presents them to the model. kagent agents consume tools exclusively through MCP servers registered
as `RemoteMCPServer` resources. kagent itself also *exposes* an MCP endpoint so that external MCP clients can
invoke kagent agents and sandboxes.

### Agent-to-Agent protocol (A2A)

A2A is an open protocol for invoking agents: it defines an Agent Card (identity and capabilities), tasks, task
state transitions (`submitted`, `working`, `input-required`, `completed`, ...), and streaming of task events.
Every kagent Agent is exposed through an A2A endpoint on the kagent gateway, and agents can call other agents
as tools.

### Agent Development Kit (ADK)

The default kagent runtime is built on an ADK, in Go or Python. The ADK implements the model loop, tool
execution, and session persistence. kagent compiles your Kubernetes configuration into the ADK's configuration
format. kagent can also run other runtimes (Codex, Claude Code, or your own image) behind the same API.

## The kagent resource model

kagent 1.0 deliberately separates *what an agent does* from *how it is allowed to run*.

```mermaid
flowchart TB
    subgraph authored["Authored as Kubernetes resources (api.kagent.dev/v1alpha3)"]
        MC[ModelConfig<br/>provider, model, API key Secret]
        MCP[RemoteMCPServer<br/>tool server URL, protocol]
        AT[AgentTemplate<br/>prompt, model ref, tools, skills, subagents]
        H[Harness<br/>runtime type, workload image, WorkerPool, snapshots]
        EP[EgressPolicy<br/>extra HTTPS origins, injected credentials]
        AG[Agent<br/>template inline or ref + harnessRef]
        ST[SandboxTemplate<br/>tools image for standalone sandboxes]
    end
    subgraph runtime["Runtime state (PostgreSQL + Substrate)"]
        REV[Prepared revision<br/>immutable, digest-addressed]
        SES[Session<br/>one conversation]
        ACT[Actor<br/>sandboxed process]
        SB[Sandbox<br/>scratch environment]
    end
    AT --> MC
    AT --> MCP
    AG --> AT
    AG --> H
    AG --> EP
    AG --> REV --> SES --> ACT
    ST --> SB
```

| Resource | Owned by | Purpose |
| --- | --- | --- |
| `ModelConfig` | Model or platform team | LLM provider, model name, credentials Secret, provider-specific tuning |
| `ModelProviderConfig` | Platform team | Discovers models from an OpenAI-compatible endpoint (for example an internal LLM gateway) and generates ModelConfigs for them |
| `RemoteMCPServer` | Tool owner | An MCP server endpoint (Streamable HTTP or SSE), headers, TLS, which namespaces may use it |
| `AgentTemplate` | Agent author | Portable behavior: system prompt, model reference, MCP tool bindings, skills, plugins, subagents, output schema |
| `Harness` | Platform team | Runtime choice (`kagent`, `codex`, `claude`, `byo`), workload image overrides, env, WorkerPool, snapshot location, memory and compaction policy |
| `Agent` | Agent owner | Pairs exactly one template (inline or by reference) with exactly one Harness; selects egress policies; carries readiness status |
| `EgressPolicy` | Platform or security team | Additional HTTP(S) origins an Agent or Sandbox may reach, with gateway-injected credentials |
| `SandboxTemplate` | Platform team | Tools image and policy for standalone scratch environments |

Runtime objects that are **not** Kubernetes resources:

| Object | Stored in | Meaning |
| --- | --- | --- |
| Prepared revision | PostgreSQL and Substrate | Immutable compiled form of an Agent at a point in time |
| `Session` | PostgreSQL, exposed over gRPC | One conversation, pinned to one revision, backed by one Substrate Actor |
| `Sandbox` | PostgreSQL, exposed over gRPC and MCP | An owner-scoped scratch environment with process and file APIs and a TTL |
| Checkpoint | PostgreSQL plus a Substrate snapshot tag | A named, immutable restart point of a Session that can be forked |

## Runtimes (Harness types)

| Harness variant | What runs inside the Actor | Typical use |
| --- | --- | --- |
| `kagent` | kagent Go ADK (default) or Python ADK | General-purpose operational agents defined entirely in YAML |
| `codex` | OpenAI Codex App Server | Coding agents that need a full coding toolchain; requires OpenAI Responses API or Bedrock |
| `claude` | Claude Code | Coding and analysis agents on Anthropic, Bedrock, or Vertex models |
| `byo` | Your own digest-pinned image | Agents written in another framework (LangGraph, CrewAI, OpenAI Agents SDK, custom) that implement the kagent runtime contract |

## Key properties to remember

- **Every conversation is its own sandboxed process.** A Session maps to a Substrate Actor in a gVisor (or
  microVM) sandbox. There is no shared long-running agent Pod.
- **Idle agents cost close to nothing.** After a turn completes, the Actor is suspended to a snapshot and its
  Worker slot is released. The next message resumes it, possibly on a different Worker.
- **Configuration is compiled, not interpreted.** Editing an Agent produces a new immutable revision. Running
  Sessions stay pinned to the revision they started on.
- **Credentials never enter the sandbox.** Model keys and API tokens are injected by the Substrate egress
  gateway at request time.
- **Network access is deny-by-default.** An Actor can reach only the model endpoint, MCP servers, and artifact
  sources inferred from its configuration, plus origins granted by `EgressPolicy`.

Next: [02 - Architecture](02-architecture.md).
