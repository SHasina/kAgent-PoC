# kagent on Kubernetes: Field Guide and Reference Implementation

A structured guide to [kagent](https://kagent.dev) 1.x, the CNCF Sandbox framework for running AI agents as
Kubernetes-native workloads, together with a reproducible proof of concept on a local kind cluster.

The guide moves from fundamentals to platform-level design: what kagent is, how its control plane compiles
and runs agents on Agent Substrate, how sandboxing and orchestration work, how to observe it, and when it is
(and is not) the right architectural choice.

All content targets **kagent v1.0.x** (`api.kagent.dev/v1alpha3`) running on **Agent Substrate v1.0.x**.
kagent 1.0 is a new API on a new runtime; material written for the 0.x line (`kagent.dev/v1alpha2`, agents as
Deployments, `ToolServer`, `SandboxAgent`) does not apply directly. See
[Migration notes](docs/12-migration-from-0x.md).

## Learning path

| Level | Document | What you get |
| --- | --- | --- |
| Foundation | [01 - Concepts](docs/01-concepts.md) | Agents, tools, MCP, A2A, and the kagent resource model in plain terms |
| Foundation | [02 - Architecture](docs/02-architecture.md) | Control plane, compilation pipeline, runtime path, data ownership |
| Intermediate | [03 - Installation and setup](docs/03-installation.md) | kind, CLI install, direct Helm install, production checklist |
| Intermediate | [04 - Using and creating agents](docs/04-using-and-creating-agents.md) | Default Harnesses, built-in tools, writing AgentTemplates, Harnesses, Agents |
| Intermediate | [05 - Design logic](docs/05-design-logic.md) | Why the API is split the way it is; revisions, immutability, policy boundaries |
| Advanced | [06 - Agent Substrate](docs/06-agent-substrate.md) | Actors, Workers, WorkerPools, atespaces, snapshots, placement |
| Advanced | [07 - Sandboxes and SandboxAgent](docs/07-sandboxes.md) | gVisor and microVM isolation, standalone Sandboxes, the 0.x SandboxAgent, agent-sandbox comparison |
| Advanced | [08 - Orchestration](docs/08-orchestration.md) | Sessions, A2A gateway, subagents, MCP tools, human-in-the-loop, checkpoints and forks |
| Advanced | [09 - Security model](docs/09-security.md) | Identity, egress policy, credential injection, RBAC boundaries |
| Advanced | [10 - Observability](docs/10-observability.md) | OpenTelemetry contract, metrics, status conditions, debugging |
| Decision | [11 - When to use kagent](docs/11-when-to-use.md) | Decision drivers, fit and non-fit scenarios, alternatives evaluated |
| Reference | [12 - Migration from 0.x](docs/12-migration-from-0x.md) | Resource mapping and breaking changes |
| Reference | [13 - Troubleshooting](docs/13-troubleshooting.md) | Failure modes by symptom |

## Proof of concept

[`poc/`](poc/README.md) builds a complete, self-contained environment on kind:

```mermaid
flowchart LR
    subgraph kind["kind cluster (Kubernetes 1.35, PodCertificateRequest enabled)"]
        subgraph ate["ate-system"]
            SUB[Substrate control plane<br/>ate-api, atenet router, egress gateway]
            ATELET[atelet DaemonSet]
        end
        subgraph kagentns["kagent"]
            CTRL[kagent controller<br/>A2A gateway, MCP, gRPC]
            UI[kagent UI]
            PG[(PostgreSQL)]
            TOOLS[kagent-tools MCP server]
            WP[WorkerPool workers<br/>gVisor actors]
        end
        subgraph poc["poc-tools"]
            RB[runbook-mcp<br/>custom MCP server]
        end
        subgraph demo["demo-apps"]
            BAD[Intentionally broken workloads]
        end
        OTEL[OpenTelemetry Collector + Jaeger]
    end
    CTRL --> SUB --> WP
    WP -->|MCP over egress gateway| TOOLS
    WP -->|MCP over egress gateway| RB
    TOOLS -->|read-only K8s API| BAD
    WP -->|OTLP traces| OTEL
```

The lab covers:

1. A kind cluster configured for Substrate (pod certificates, ClusterTrustBundles).
2. `kagent install` with a model provider of your choice (Google Gemini, OpenAI, or Anthropic).
3. **Using an existing capability**: an Agent on the default `kagent-default` Harness wired to the built-in
   `kagent-tools` MCP server, restricted to read-only Kubernetes tools.
4. **Creating new capability**: a custom MCP server (`runbook-mcp`), a reusable `AgentTemplate` with a
   subagent, a platform-owned `Harness` with context compaction, and an `Agent` that composes them.
5. Human-in-the-loop approval on a mutating tool.
6. Egress policy for an external API.
7. A standalone `Sandbox` from a `SandboxTemplate` for command execution.
8. OpenTelemetry traces into Jaeger.

Start at [poc/README.md](poc/README.md). To run every step by hand without the helper scripts, follow
[poc/STEP-BY-STEP.md](poc/STEP-BY-STEP.md) (bash) or
[poc/STEP-BY-STEP-POWERSHELL.md](poc/STEP-BY-STEP-POWERSHELL.md) (Windows PowerShell).

## Repository layout

```
docs/                    Guide, numbered in reading order
poc/
  kind/                  kind cluster configuration
  config/                kagent CLI install configuration and Helm values overlays
  manifests/             Numbered Kubernetes manifests applied by the lab scripts
  mcp-server/            runbook-mcp: a small MCP server used as a custom tool source
  observability/         OpenTelemetry Collector and Jaeger values
  scripts/               Idempotent lab scripts (bash)
Makefile                 Entry points for the lab
```

## Version matrix

| Component | Version used | Notes |
| --- | --- | --- |
| kagent | v1.0.1 | Pinned in `poc/scripts/env.sh` |
| Agent Substrate | v1.0.x | Installed by `kagent install` |
| Kubernetes (kind node) | v1.35.0 | Requires `PodCertificateRequest`, `ClusterTrustBundle`, `ClusterTrustBundleProjection` |
| kind | Release with `kindest/node:v1.35.0` | Node image must be Kubernetes 1.35 |
| Helm | v3.17+ | Required by the kagent CLI installer |
| MCP Python SDK | 2.3.x | For `runbook-mcp` |

## License

Apache License 2.0. See [LICENSE](LICENSE).
