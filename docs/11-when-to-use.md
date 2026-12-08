# 11 - When to Use kagent, and When Not To

kagent is a platform decision, not a library choice. It pays off when agents are a fleet that a platform team
must operate, govern, and secure. It is overhead when an agent is a single feature inside one application.

## Decision drivers

| Driver | Weight it heavily if... |
| --- | --- |
| Governance | Multiple teams will author agents and you need separation between authoring and runtime policy |
| Isolation | Agents execute code, handle untrusted input, or hold powerful tools |
| Credential safety | Model keys and API tokens must never be readable by the agent process |
| Density and cost | You expect many agents or conversations with low duty cycles |
| Kubernetes affinity | Your platform is already Kubernetes-centric, GitOps-driven, and RBAC-governed |
| Protocol neutrality | You want MCP for tools and A2A for invocation, without locking into one agent framework |
| Auditability | You need durable task history, approvals, checkpoints, and OpenTelemetry traces per conversation |

## Good fits

- **Platform-provided operational agents.** Kubernetes troubleshooting, Helm release analysis, policy review,
  incident triage, change-risk assessment, where the agent needs scoped cluster access and an audit trail.
- **Internal agent platform for many teams.** A platform team publishes Harnesses, models, tool servers, and
  egress policies; product teams author AgentTemplates in their namespaces.
- **Coding and analysis agents that execute code.** Claude Code or Codex Harnesses inside gVisor or microVM
  sandboxes, with standalone Sandboxes for scratch execution and per-task egress grants.
- **Human-approved automation.** Read freely, act only after approval, with the pause costing no compute.
- **Bursty, long-lived conversations.** Many Sessions that sit idle for hours or days between messages.
- **Mixed frameworks.** Teams using LangGraph, CrewAI, or the OpenAI Agents SDK run behind the same A2A gateway
  through BYO Harnesses.

## Poor fits

| Scenario | Why kagent is the wrong tool | Prefer |
| --- | --- | --- |
| One agent embedded in one application | Control plane, PostgreSQL, Substrate, and object storage are disproportionate | An agent SDK inside the application |
| No Kubernetes, or Kubernetes older than 1.35 | Substrate needs pod certificates and trust bundle projection | Managed agent runtimes, or an SDK on your existing platform |
| Ultra-low-latency, high-QPS inference paths | Every first message after idle pays resume latency; per-turn persistence adds overhead | A stateless service calling the model directly |
| Strict single-region, no object storage | Snapshots require S3-compatible or GCS storage | Pod-based deployments |
| Long-running background daemons holding in-memory state | `VOLUMES` snapshots preserve files, not process memory; processes stop on suspend | A Deployment or kubernetes-sigs/agent-sandbox |
| Need for cross-agent delegation with enforced lineage today | Dedicated subagent bindings and gateway-enforced delegation are deferred in 1.0 | Shared subagents now, or an orchestrator outside kagent |
| Teams unwilling to run PostgreSQL in production | The control plane depends on it for all runtime state | Managed alternatives |
| Highly regulated content without approved trace backends | Content capture is optional but tool and prompt data still flows to model providers | Self-hosted models plus careful telemetry policy, or defer adoption |

## Maturity considerations

- 1.0 is a new API (`v1alpha3`) on a new runtime, released November 2026. Expect API evolution before `v1beta1`.
- There is no in-place upgrade from 0.x; plan a fresh installation.
- Multi-replica A2A gateway coordination is not implemented. Validate high-availability behavior before
  committing to SLOs.
- The CLI install is a development topology. Production requires your own PostgreSQL, object storage, CA
  lifecycle, and Substrate configuration.

## Alternatives evaluated

| Option | Strengths | Why not chosen as the default platform |
| --- | --- | --- |
| **Agent SDK in an app** (Google ADK, LangGraph, OpenAI Agents SDK, Claude Agent SDK) | Fastest to build; full control | No shared governance, isolation, credential injection, or fleet operations; every team rebuilds them |
| **kagent 0.x model** (Deployment per agent) | Simple mental model | Idle cost per agent, no per-conversation isolation, superseded upstream |
| **kubernetes-sigs/agent-sandbox** | Kubernetes SIG project; stable Pod identity and storage per sandbox | A primitive, not a platform: no compilation, sessions, A2A, MCP tooling, HITL, or telemetry contract; one Pod per sandbox |
| **Managed cloud agent runtimes** (for example AWS Bedrock AgentCore, Google Vertex AI Agent Engine, Azure AI Foundry Agent Service) | No infrastructure to operate; integrated with the provider's identity and models | Provider lock-in, data residency constraints, limited control over isolation and network policy, harder multi-cloud and on-prem story |
| **Workflow engines with LLM steps** (Argo Workflows, Temporal, n8n) | Deterministic, mature orchestration | Agents are not workflows: open-ended tool loops, conversations, and approvals are bolted on rather than native |
| **Commercial agent gateways and platforms** | Support, enterprise features | Licensing cost and lock-in for capabilities kagent provides as open source; revisit if enterprise support is a hard requirement (Solo.io offers a commercial distribution) |

## A practical adoption path

1. **Evaluate** on kind with the PoC in this repository: one read-only operational agent, one custom MCP
   server, approvals on writes.
2. **Pilot** on a non-production cluster with production-shaped dependencies: managed PostgreSQL, S3 or GCS,
   OIDC authentication, collector-backed telemetry, and an admission policy for `harnessRef`.
3. **Platformize**: publish Harnesses and EgressPolicies as platform products; publish RemoteMCPServers with
   `allowedNamespaces`; give teams a template repository for AgentTemplates.
4. **Scale**: segment WorkerPools by sandbox class and tenant; autoscale Workers; define snapshot and
   checkpoint retention; build cost dashboards from GenAI metrics.

Next: [12 - Migration from 0.x](12-migration-from-0x.md).
