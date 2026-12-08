# 12 - Migration from 0.x

kagent 1.0 is a new API on a new runtime. There is no in-place upgrade from 0.10.x: install 1.0 fresh, with a
new database, and recreate agents. Conversation history from 0.x is not carried over. The 0.10 line continues
to receive patch releases (v0.10.7 in November 2026) while teams migrate.

## Resource mapping

| 0.x (`kagent.dev/v1alpha2`) | 1.0 (`api.kagent.dev/v1alpha3`) | Notes |
| --- | --- | --- |
| `Agent` (`type: Declarative`), run as a Deployment | `AgentTemplate` + `Harness` (`spec.kagent`) + `Agent` | Prompt, model, tools move to the template; runtime moves to the Harness |
| `Agent` (`type: BYO`) | `Harness` (`spec.byo`) + `Agent` | BYO images must implement the TaskStore contract and `/readyz`, and be digest-pinned |
| `SandboxAgent` | `Agent` | Every 1.0 agent is sandboxed |
| `AgentHarness` (`spec.substrate`) | `Harness` (`spec.substrate.workerPoolRef`, `snapshotPolicy`) | |
| Agent `systemMessage` | AgentTemplate `systemPrompt` or `systemPromptFrom` | |
| Agent memory settings | Harness `spec.kagent.memory` | Memory is now runtime policy; requires pgvector |
| `ModelConfig` | `ModelConfig` (new group) | Same concept, new API group |
| `RemoteMCPServer` (formerly `ToolServer`) | `RemoteMCPServer` (new group) | Use full DNS URLs |
| `MCPServer` (kmcp, `mcpservers.kagent.dev`) | Deploy the MCP server yourself and register a `RemoteMCPServer` | kmcp CRD no longer installed by the chart |
| Agents as tools (`type: Agent` tool) | `tools[].subAgent.templateRef` (shared, in-process) | Dedicated `agentRef` bindings deferred |
| Bundled agents (`k8s-agent`, `helm-agent`, `istio-agent`, ...) | Compose from `kagent-tool-server` with allowlists | Not shipped in 1.0 |
| Bundled Grafana MCP server | Not installed | Deploy separately if needed |

## Breaking behaviors

- Runtime environment variables are prefixed `KAGENT_`. Unprefixed variables that worked in 0.x are ignored.
- Every runtime-facing URL (model, MCP, telemetry) must be a full DNS name; literal IPs are not supported.
- Agents need egress: in-cluster services that were reachable from a 0.x Deployment are reachable from a 1.0
  Actor only if inferred from configuration or granted by `EgressPolicy`.
- Kubernetes 1.35 with pod certificates is required.
- PostgreSQL is mandatory (the CLI deploys a development instance).
- Session history lives in PostgreSQL behind gRPC and A2A; there is no Session CRD.

## Side-by-side example

0.x:

```yaml
apiVersion: kagent.dev/v1alpha2
kind: Agent
metadata:
  name: k8s-helper
  namespace: kagent
spec:
  type: Declarative
  description: Kubernetes helper
  declarative:
    modelConfig: default-model-config
    systemMessage: You are a Kubernetes assistant.
    tools:
      - type: McpServer
        mcpServer:
          apiGroup: kagent.dev
          kind: RemoteMCPServer
          name: kagent-tool-server
          toolNames: [k8s_get_resources, k8s_get_pod_logs]
```

1.0:

```yaml
apiVersion: api.kagent.dev/v1alpha3
kind: Agent
metadata:
  name: k8s-helper
  namespace: kagent
spec:
  harnessRef:
    name: kagent-default
  template:
    inline:
      description: Kubernetes helper
      modelConfig:
        name: default-model-config
      systemPrompt: You are a Kubernetes assistant.
      tools:
        - mcp:
            server: {apiGroup: api.kagent.dev, kind: RemoteMCPServer, name: kagent-tool-server}
            tools: [k8s_get_resources, k8s_get_pod_logs]
```

## Suggested migration sequence

1. Inventory 0.x Agents, ToolServers or RemoteMCPServers, MCPServers, and ModelConfigs.
2. Install 1.0 on a new cluster or namespace set (if both APIs coexist, always use qualified names such as
   `agents.api.kagent.dev`).
3. Recreate ModelConfigs and RemoteMCPServers in the new group with full DNS URLs.
4. Define platform Harnesses and EgressPolicies first, then convert agents into AgentTemplates.
5. Validate each Agent reaches `Ready` and passes a scripted conversation test.
6. Cut clients over to the 1.0 A2A endpoints (`/agents/{namespace}/{name}`).
7. Decommission the 0.x installation after the history retention window.

Next: [13 - Troubleshooting](13-troubleshooting.md).
