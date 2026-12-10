# 04 - Using and Creating Agents

This chapter walks from consuming what an installation already provides to authoring every resource yourself.
All examples use `api.kagent.dev/v1alpha3`. If a cluster also has the legacy 0.x CRDs installed, qualify
resource names (`kubectl get agents.api.kagent.dev`).

## What a fresh installation gives you

| Resource | Name | Purpose |
| --- | --- | --- |
| `ModelConfig` | `default-model-config` | The provider selected at install time (CLI default: OpenAI `gpt-5-mini`, Responses API) |
| `Harness` | `kagent-default` | kagent Go ADK runtime on WorkerPool `kagent-default` |
| `Harness` | `codex-default` | Codex runtime (needs an OpenAI Responses or Bedrock ModelConfig) |
| `Harness` | `claude-default` | Claude Code runtime (needs an Anthropic, Bedrock, or Vertex ModelConfig) |
| `RemoteMCPServer` | `kagent-tool-server` | The built-in `kagent-tools` MCP server (Kubernetes, Helm, Istio, Cilium, Prometheus tools) |
| `WorkerPool` (`ate.dev/v1`) | `kagent-default` | gVisor Workers that host Actors |

kagent 1.0 does not pre-install a catalog of agents. The 0.x chart's `k8s-agent`, `helm-agent`, `istio-agent`
and similar are not part of 1.0; you compose equivalents from the built-in tool server, as below.

Inspect them:

```bash
kubectl get modelconfigs,harnesses,remotemcpservers -n kagent
kubectl get remotemcpserver kagent-tool-server -n kagent -o jsonpath='{.status.discoveredTools[*].name}' | tr ' ' '\n'
```

`status.discoveredTools` is populated by the controller's catalog discovery and is the authoritative list of
tool names to use in bindings.

## Level 1: Use existing building blocks

The smallest useful agent: an inline template, the default model, the built-in tool server restricted to
read-only tools, and the default Harness.

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Agent
metadata:
  name: k8s-readonly
  namespace: kagent
spec:
  harnessRef:
    name: kagent-default
  template:
    inline:
      description: Read-only Kubernetes inspector.
      modelConfig:
        name: default-model-config
      systemPrompt: |
        You are a Kubernetes inspector. You may only read cluster state.
        Always state which namespace and resource you inspected.
      tools:
        - mcp:
            server:
              kind: RemoteMCPServer
              name: kagent-tool-server
            tools:
              - k8s_get_resources
              - k8s_describe_resource
              - k8s_get_events
              - k8s_get_pod_logs
              - k8s_get_resource_yaml
```

```bash
kubectl apply -f agent.yaml
kubectl wait agent/k8s-readonly -n kagent --for=condition=Ready --timeout=5m

SESSION=$(kagent agent session create --agent k8s-readonly -n kagent -o json | grep -oE '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' | head -1)
kagent agent invoke --session "$SESSION" -n kagent --stream --task "Which pods in demo-apps are not Running, and why?"
```

Notes:

- Omitting `tools` in a binding exposes every tool on the server and produces a warning on the Agent. Always
  allowlist in shared environments: the built-in server includes mutating tools such as `k8s_apply_manifest`,
  `k8s_delete_resource`, `k8s_patch_resource`, and `k8s_execute_command`.
- The first `Ready` takes longer than later edits: the golden Actor must boot and snapshot.
- `kagent agent invoke` without `--stream` waits for the final result.

## Level 2: Create a custom tool source

Any MCP server reachable over Streamable HTTP or SSE can be registered. The PoC ships `runbook-mcp`
([`poc/mcp-server`](../poc/mcp-server)), deployed as an ordinary Deployment and Service in `poc-tools`.

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: RemoteMCPServer
metadata:
  name: runbook-mcp
  namespace: kagent
spec:
  description: Service catalog, runbooks, and incident notes.
  protocol: STREAMABLE_HTTP
  url: http://runbook-mcp.poc-tools.svc.cluster.local:8000/mcp
  timeout: 30s
```

Rules that matter:

- **Use the full DNS name.** Substrate only answers DNS queries for hostnames matched by the Actor's egress
  policy, so search-domain expansion of a short name such as `runbook-mcp.poc-tools` fails.
- **Literal IPs are not supported** as egress destinations.
- **Egress is inferred.** Binding a RemoteMCPServer automatically adds its origin to the Actor's egress rules;
  you do not need an `EgressPolicy` for it.
- **Namespace scope.** A RemoteMCPServer is usable only from its own namespace unless
  `spec.allowedNamespaces` says otherwise (`from: All | Same | Selector`).
- **Header credentials** come from `spec.headersFrom` (Secret or ConfigMap). Secret-backed headers are injected by
  the egress gateway and never enter the sandbox.

## Level 3: Reusable AgentTemplates and subagents

An `AgentTemplate` is portable behavior with no runtime status. Several Agents can reference one template,
pairing it with different Harnesses or egress grants.

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: AgentTemplate
metadata:
  name: log-analyst
  namespace: kagent
spec:
  description: Reads pod logs and events and summarizes failure signatures.
  modelConfig:
    name: default-model-config
  systemPrompt: |
    You analyze Kubernetes pod logs and events. Return the failure signature,
    the first error line, and the most likely cause in at most five bullet points.
  tools:
    - mcp:
        server: {kind: RemoteMCPServer, name: kagent-tool-server}
        tools: [k8s_get_pod_logs, k8s_get_events]
---
apiVersion: api.kagent.dev/v1alpha3
kind: AgentTemplate
metadata:
  name: sre-triage
  namespace: kagent
spec:
  description: Triage agent that correlates cluster state with the service catalog and runbooks.
  modelConfig:
    name: default-model-config
  systemPromptFrom:
    name: sre-triage-prompt
    key: prompt.md
  tools:
    - mcp:
        server: {kind: RemoteMCPServer, name: kagent-tool-server}
        tools: [k8s_get_resources, k8s_describe_resource, k8s_get_events]
    - mcp:
        server: {kind: RemoteMCPServer, name: runbook-mcp}
        tools: [get_service, list_services, find_runbook]
    - mcp:
        server: {kind: RemoteMCPServer, name: runbook-mcp-actions}
        tools: [record_incident_note]
        requireApproval: true
    - subAgent:
        name: log_analyst
        description: Delegate log and event analysis for a specific pod.
        templateRef:
          name: log-analyst
```

Design points:

- `systemPromptFrom` keeps long prompts in a ConfigMap so prompt changes are reviewed like code.
- `requireApproval: true` pauses the task in `input-required` before each call to the bound tools. The user
  approves or rejects through the UI, CLI, or any A2A client that implements the kagent HITL extension. The
  same MCP server is registered twice (`runbook-mcp` and `runbook-mcp-actions`) so read tools run freely while
  the write tool is gated.
- `subAgent.templateRef` compiles the child into the **same** Actor under the parent's Harness. It is a native
  in-process subagent, not a separate deployment, and shares the parent's network grant.
- In the kagent (Go ADK) runtime a subagent is a **hand-off**, not a call that returns: the parent invokes
  `transfer_to_agent`, and the child keeps control of the conversation until it transfers back. Tell the child
  in its prompt to hand control back to its parent when done; otherwise its reply ends the turn and later
  messages in the session go to the child.
- Template trees are checked for missing references and cycles before compilation.

## Level 4: Your own Harness

Platform teams own Harnesses; agent authors reference them. Kubernetes RBAC controls who may create
Harnesses; an admission policy is needed if authors must be restricted to an allowlist of `harnessRef` values.

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Harness
metadata:
  name: sre-standard
  namespace: kagent
spec:
  kagent:
    compaction:
      compactionInterval: 8
      overlapSize: 2
  env:
    - name: TZ
      value: UTC
  substrate:
    workerPoolRef:
      name: kagent-default
    snapshotPolicy:
      location: s3://ate-snapshots/kagent/sre-standard/
```

| Field | Meaning |
| --- | --- |
| `spec.kagent` / `codex` / `claude` / `byo` | Exactly one runtime variant |
| `spec.kagent.compaction` | Context compaction policy for long conversations (optionally a separate summarizer ModelConfig) |
| `spec.kagent.memory` | Long-term memory with an embedding ModelConfig and TTL; requires pgvector in PostgreSQL |
| `spec.workload` | Optional image, command, args override. Built-in runtimes default to the release image; BYO requires a digest-pinned image |
| `spec.env` | Literal environment values. At most 32 variables; credential variables are rejected |
| `spec.substrate.workerPoolRef` | WorkerPool in the same namespace; its sandbox class (gVisor or microVM) applies |
| `spec.substrate.snapshotPolicy.location` | Object-store prefix for this Harness's snapshots |

Changing any of these produces a new revision. Existing Sessions keep running on the old one.

## Level 5: Compose the Agent

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Agent
metadata:
  name: sre-triage
  namespace: kagent
spec:
  template:
    ref:
      name: sre-triage
  harnessRef:
    name: sre-standard
  egressPolicyRefs:
    - name: github-api
```

Check status:

```bash
kubectl get agent sre-triage -n kagent -o yaml | yq '.status'
```

```yaml
status:
  conditions:
    - type: Accepted
    - type: ResolvedRefs
    - type: Compatible
    - type: EgressPoliciesApplied
    - type: Ready
  desiredRevision: sha256:...
  latestSuccessfulRevision: sha256:...
  workloadImage: ghcr.io/kagent-dev/kagent/golang-adk@sha256:...
```

## Other runtimes

### Claude Code or Codex

Swap the Harness and use a compatible ModelConfig; the template stays the same.

```yaml
spec:
  template:
    ref: {name: code-review}
  harnessRef:
    name: claude-default     # requires an Anthropic, Bedrock, or Vertex ModelConfig in the template
```

Codex requires an OpenAI model on the Responses API (`openAI.apiFormat: responses`) or Bedrock. Codex approvals
are disabled by policy in 1.0.

### Bring your own runtime

A `byo` Harness runs a digest-pinned image that implements private A2A gRPC, `/readyz`, and the TaskStore
contract at `runtime.control_plane_url`. kagent provides Go and Python runtime builders, and runtime
integrations exist for LangGraph, CrewAI, and the OpenAI Agents SDK. An upstream A2A server with only an
in-memory task store is not sufficient.

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Harness
metadata:
  name: langgraph-runtime
  namespace: kagent
spec:
  byo: {}
  workload:
    image: registry.example.com/agents/research@sha256:<digest>
    command: ["python", "-m", "research_agent"]
  substrate:
    workerPoolRef: {name: kagent-default}
    snapshotPolicy: {location: s3://ate-snapshots/kagent/byo/}
```

## Working with sessions

| Task | Command |
| --- | --- |
| List agents | `kagent agent list -n kagent` |
| Show an agent | `kagent agent get sre-triage -n kagent` |
| List templates | `kagent agent template list -n kagent` |
| Create a session | `kagent agent session create --agent sre-triage -n kagent` |
| Send a task | `kagent agent invoke --session <id> -n kagent --task "..." --stream` |
| Read a session | `kagent agent session get <id> -n kagent` |
| Delete a session | `kagent agent session delete <id> -n kagent [--force]` |
| Interactive TUI | `kagent` |

Sessions are also reachable over A2A at `/agents/kagent/sre-triage` on the controller's HTTP port, and over
MCP at `/mcp`.

Next: [05 - Design logic](05-design-logic.md).
